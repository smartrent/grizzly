defmodule Grizzly.Backends.Zwrap.Inventory do
  @moduledoc false

  alias Grizzly.Backends.Zwrap.Directory
  alias Grizzly.Directory.Database
  alias Grizzly.ZWave.Command
  alias Grizzly.ZWave.CommandClasses
  alias Grizzly.ZWave.Commands
  alias Grizzly.ZWave.DeviceClasses

  @queries [
    :node_list_get,
    :failed_node_list_get,
    :node_info_cached_get,
    :network_management_multi_channel_end_point_get,
    :network_management_multi_channel_capability_get
  ]

  def query?(name), do: name in @queries
  def pending?(state), do: Map.has_key?(state.operations, :inventory)

  # Native NM queries have no opaque context. Keep one slot through terminal
  # callback (and, for failed inventory, the subsequent SQL observation), even
  # if the logical request has already gone away.
  def submit(state, entry) when map_size(state.operations) == 0 do
    case entry.command.name do
      name when name in [:node_list_get, :failed_node_list_get] ->
        with :ok <- state.api.get_node_list(state.controller) do
          reserve(state, entry, :node_list)
        end

      :node_info_cached_get ->
        with {:ok, node} <- target(state, entry.command),
             {:ok, age} <- max_age(Command.param!(entry.command, :max_age)),
             :ok <- state.api.get_node_info(state.controller, node, age) do
          reserve(state, entry, :node_info, node: node)
        end

      _ ->
        with {:ok, node} <- target(state, entry.command),
             :ok <- validate_endpoint(entry.command) do
          {:ok, snapshot(state, entry, node: node)}
        end
    end
  end

  def submit(_state, _entry), do: {:error, :busy}

  defp target(state, command) do
    case Command.param!(command, :node_id) do
      id when id in [0, :gateway] -> {:ok, state.controller_id}
      id when id in 1..232 or id in 256..4000 -> {:ok, id}
      _ -> {:error, :invalid_node_id}
    end
  end

  defp max_age(:force_update), do: {:ok, 0}
  defp max_age(:infinity), do: {:ok, 15}
  defp max_age(age) when age in 1..14, do: {:ok, age}
  defp max_age(_), do: {:error, :invalid_max_age}

  defp validate_endpoint(%{name: :network_management_multi_channel_capability_get} = command) do
    if Command.param!(command, :end_point) in 0..127,
      do: :ok,
      else: {:error, :invalid_endpoint}
  end

  defp validate_endpoint(_), do: :ok

  defp reserve(state, entry, stage, extra \\ []) do
    {:ok, put_in(state.operations[:inventory], Map.new([stage: stage, entry: entry] ++ extra))}
  end

  defp snapshot(state, entry, extra) do
    selection = if extra[:node], do: {:node, extra[:node]}, else: :nodes
    request = Directory.request_snapshot(state.controller, selection)
    {:ok, state} = reserve(state, entry, :directory, [request: request] ++ extra)
    state
  end

  def handle_event(state, :node_list_report, fields) do
    case state.operations[:inventory] do
      %{stage: :node_list, entry: entry} ->
        case list_params(fields, state.controller_id) do
          {:ok, params} ->
            finish_list(state, entry, params)

          error ->
            finish(state, entry, error)
        end

      _ ->
        state
    end
  end

  def handle_event(state, :node_info_report, fields) do
    case state.operations[:inventory] do
      %{stage: :node_info, entry: entry, node: node} when fields.node_id == node ->
        case info_params(fields) do
          {:ok, params} -> finish_report(state, entry, :node_info_cached_report, params)
          error -> finish(state, entry, error)
        end

      _ ->
        # A different target is not evidence of retirement of the accepted query.
        state
    end
  end

  defp finish_list(state, %{command: %{name: :failed_node_list_get}} = entry, params) do
    cond do
      params[:status] != :latest ->
        finish(state, entry, {:error, :inventory_outdated})

      System.monotonic_time(:millisecond) >= entry.deadline_at ->
        finish(state, entry, {:error, :deadline_expired})

      not Enum.any?(state.pending, &(&1.pid == entry.pid and &1.attempt == entry.attempt)) ->
        finish(state, entry, {:error, :cancelled})

      true ->
        snapshot(state, entry, members: params[:node_ids])
    end
  end

  defp finish_list(state, entry, params),
    do: finish_report(state, entry, :node_list_report, params)

  def handle_message(message, state) do
    case state.operations[:inventory] do
      %{stage: :directory, request: request, entry: entry} = operation ->
        case :gen_server.check_response(message, request) do
          {:reply, {:ok, data}} ->
            finish(state, entry, directory_report(operation, data, state.controller_id))

          {:reply, {:error, _} = error} ->
            finish(state, entry, error)

          {:error, _} ->
            finish(state, entry, {:error, :directory_down})

          :no_reply ->
            state
        end

      _ ->
        state
    end
  end

  defp finish_report(state, entry, name, params),
    do: finish(state, entry, command(entry, name, params))

  defp finish(state, entry, result) do
    send(entry.pid, {:backend_query_result, entry.ref, entry.attempt, result})
    %{state | operations: Map.delete(state.operations, :inventory)}
  end

  defp command(entry, name, params) do
    Commands.create(name, [seq_number: Command.param(entry.command, :seq_number, 0)] ++ params)
  end

  defp list_params(
         %{result: :success, controller_id: id, list_status: status, node_ids: ids},
         id
       )
       when status in [:latest_list, :no_guarantee] and is_list(ids) do
    if valid_ids?(ids, 0) and id in ids do
      {:ok,
       [
         controller_id: id,
         node_ids: ids,
         status: if(status == :latest_list, do: :latest, else: :outdated),
         source: :ncp
       ]}
    else
      {:error, :invalid_node_list}
    end
  end

  defp list_params(%{result: :error}, _), do: {:error, :inventory_unavailable}
  defp list_params(_, _), do: {:error, :invalid_node_list}

  defp valid_ids?([], _), do: true

  defp valid_ids?([id | rest], previous)
       when (id in 1..232 or id in 256..4000) and id > previous,
       do: valid_ids?(rest, id)

  defp valid_ids?(_, _), do: false

  defp info_params(%{
         node_id: node,
         result: result,
         interview_complete?: complete?,
         security_failed?: failed?,
         status: status,
         age: age,
         capability: capability,
         security: security,
         granted_keys_mask: keys,
         basic_device_class: basic,
         generic_device_class: generic,
         specific_device_class: specific,
         command_class_bytes: classes
       })
       when (node in 1..232 or node in 256..4000) and
              ((result == :success and status == :ok) or
                 (result == :error and status in [:unknown, :not_responding])) and
              is_boolean(complete?) and is_boolean(failed?) and (not failed? or not complete?) and
              (status != :unknown or (not complete? and not failed?)) and age in 0..15 and
              capability in 0..255 and
              security in 0..255 and keys in 0..255 and
              basic in 0..255 and generic in 0..255 and specific in 0..255 and
              is_binary(classes) and byte_size(classes) <= 246 do
    generic_class = DeviceClasses.decode_generic(generic)

    {:ok,
     [
       node_id: node,
       status: status,
       interview_complete?: complete?,
       security_failed?: failed?,
       age: age,
       listening?: Bitwise.band(capability, 0x80) != 0,
       basic_device_class: DeviceClasses.decode_basic(basic),
       generic_device_class: generic_class,
       specific_device_class: DeviceClasses.decode_specific(generic_class, specific),
       command_classes: CommandClasses.command_class_list_from_binary(classes),
       command_class_bytes: classes,
       granted_keys_mask: keys,
       capability: capability,
       security: security,
       source: :native_node_info
     ]}
  end

  defp info_params(_), do: {:error, :invalid_node_info}

  defp directory_report(operation, %{network: %{"nodeid" => id}} = data, id) do
    case operation do
      %{entry: entry, members: members} ->
        failed_report(entry, data.nodes, members, id)

      %{entry: entry, node: node} ->
        endpoint_report(entry, data, node)
    end
  end

  defp directory_report(_, _, _), do: {:error, :directory_identity_mismatch}

  defp failed_report(entry, nodes, members, controller) do
    members = MapSet.new(members)

    candidates =
      Enum.filter(nodes, fn node ->
        node.id != controller and MapSet.member?(members, node.id) and node.mode[:deleted] != true
      end)

    # An operational failure is a persisted decision, not a verdict based on
    # one host TX or a mailbox deadline. Report probe failures separately; a
    # sleeping/unclassified device can legitimately fail an interview.
    operational =
      ids_matching(candidates, &(&1.state == :failing and &1.mode[:failed] == true))

    interview =
      ids_matching(candidates, fn node ->
        node.state == :probe_fail and node.mode[:mode] in [:always_listening, :flirs]
      end)

    classified =
      ids_matching(candidates, &(&1.state == :done and &1.mode[:failed] == false)) ++
        operational ++ interview

    unknown = members |> MapSet.delete(controller) |> MapSet.difference(MapSet.new(classified))

    command(entry, :failed_node_list_report,
      node_ids: Enum.sort(operational ++ interview),
      operational_failed_node_ids: operational,
      interview_failed_node_ids: interview,
      unclassified_node_ids: Enum.sort(unknown),
      source: :resource_directory,
      membership_status: :latest
    )
  end

  defp ids_matching(nodes, predicate),
    do: nodes |> Enum.filter(predicate) |> Enum.map(& &1.id) |> Enum.sort()

  defp endpoint_report(entry, data, node_id) do
    case Enum.find(data.nodes, &(&1.id == node_id and &1.mode[:deleted] != true)) do
      nil ->
        {:error, :node_not_in_directory}

      node ->
        endpoints = Enum.filter(data.endpoints, &(&1["nodeid"] == node_id))

        case entry.command.name do
          :network_management_multi_channel_end_point_get ->
            endpoint_count(entry, node, endpoints)

          :network_management_multi_channel_capability_get ->
            capability(entry, node, endpoints)
        end
    end
  end

  defp endpoint_count(entry, node, endpoints) do
    ids = Enum.map(endpoints, & &1["endpointid"])
    aggregated = node.aggregated_endpoint_count
    individual = if is_integer(aggregated), do: length(ids) - 1 - aggregated

    cond do
      node.state not in [:done, :failing] ->
        {:error, :incomplete_node_info}

      0 not in ids or Enum.uniq(ids) != ids or not Enum.all?(ids, &(&1 in 0..127)) or
        aggregated not in 0..127 or individual not in 0..127 ->
        {:error, :invalid_endpoint_cache}

      true ->
        command(entry, :network_management_multi_channel_end_point_report,
          node_id: node.id,
          individual_end_points: individual,
          aggregated_end_points: aggregated,
          source: :resource_directory,
          cache_state: node.state,
          last_update: node.last_update
        )
    end
  end

  defp capability(entry, node, endpoints) do
    endpoint_id = Command.param!(entry.command, :end_point)

    case Enum.filter(endpoints, &(&1["endpointid"] == endpoint_id)) do
      [endpoint] ->
        endpoint_capability(entry, node, endpoint)

      [] when node.state in [:done, :failing] ->
        {:error, :endpoint_not_found}

      [] ->
        {:error, :incomplete_node_info}

      _ ->
        {:error, :invalid_endpoint_cache}
    end
  end

  defp endpoint_capability(entry, node, endpoint) do
    # Aggregate membership is stored as a list of endpoint IDs, not a bitmap.
    # An aggregate may have members but no discovered device classes/NIF.
    members = endpoint["aggr"] || <<>>
    info = endpoint["info"] || <<>>

    if is_binary(members) and byte_size(members) <= 127 and is_binary(info) and
         byte_size(info) <= 255 do
      decoded = Database.decode_endpoint_record(endpoint)
      known? = endpoint["state"] == 9 and byte_size(info) >= 2

      command(entry, :network_management_multi_channel_capability_report,
        node_id: node.id,
        end_point: decoded.id,
        generic_device_class: decoded.generic_device_class || :unknown,
        specific_device_class: decoded.specific_device_class || :unknown,
        command_classes: decoded.command_classes,
        endpoint_info: info,
        aggregated_members: :binary.bin_to_list(members),
        capabilities_known?: known?,
        endpoint_state: endpoint["state"],
        cache_state: node.state,
        last_update: node.last_update,
        source: :resource_directory
      )
    else
      {:error, :invalid_endpoint_cache}
    end
  end
end
