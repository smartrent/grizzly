defmodule Grizzly.Backends.Zwrap.Management do
  @moduledoc false

  alias Grizzly.Backends.Zwrap, as: Backend
  alias Grizzly.Backends.Zwrap.Capabilities
  alias Grizzly.Backends.Zwrap.Inventory
  alias Grizzly.Report
  alias Grizzly.ZWave.Command
  alias Grizzly.ZWave.CommandClasses
  alias Grizzly.ZWave.CommandClasses.NodeProvisioning
  alias Grizzly.ZWave.Commands
  alias Grizzly.ZWave.Commands.NodeInformationSend
  alias Grizzly.ZWave.DeviceClasses
  alias Grizzly.ZWave.DSK
  alias Grizzly.ZWave.Security
  alias Grizzly.ZWave.SmartStart.MetaExtension

  def local?(command) do
    command.command_class in [
      :network_management_inclusion,
      :network_management_basic_node,
      :network_management_proxy,
      :network_management_installation_maintenance,
      :node_provisioning,
      :zip_gateway,
      :zip,
      :zip_nd
    ]
  end

  def submit(state, entry) do
    cond do
      Command.param(entry.command, :tx_opt, :explore) != :explore ->
        {:error, :unsupported_backend_option}

      Inventory.pending?(state) ->
        {:error, :busy}

      Inventory.query?(entry.command.name) ->
        if state[:native_operation], do: {:error, :busy}, else: Inventory.submit(state, entry)

      true ->
        dispatch(entry.command.name, state, entry)
    end
  rescue
    _error in [ArgumentError, FunctionClauseError, MatchError, KeyError] ->
      {:error, :invalid_backend_argument}
  end

  def application_query(state, entry) do
    with {:ok, info} <- Capabilities.query(state),
         {:ok, report} <- Capabilities.report(info, entry.command, :local) do
      send(entry.pid, {:backend_report, entry.ref, report})
      {:ok, state}
    end
  end

  defp dispatch(:application_node_info_get, state, entry), do: application_query(state, entry)

  defp dispatch(:node_add, state, entry) do
    case Command.param(entry.command, :mode, :node_add_s2_any) do
      :node_add_stop ->
        stop_operation(state, entry, :inclusion, :abort_inclusion)

      :node_add_any ->
        begin_operation(state, entry, :inclusion, :start_unsecure_inclusion)

      mode when mode in [:node_add_s2_any, :node_add_any_s2] ->
        begin_operation(state, entry, :inclusion, :start_secure_inclusion)

      _ ->
        {:error, :unsupported_backend_option}
    end
  end

  defp dispatch(:node_remove, state, entry) do
    case Command.param(entry.command, :mode, :remove_node_any) do
      :remove_node_stop -> stop_operation(state, entry, :exclusion, :abort_exclusion)
      :remove_node_any -> begin_operation(state, entry, :exclusion, :start_exclusion)
      _ -> {:error, :unsupported_backend_option}
    end
  end

  defp dispatch(:node_add_keys_set, state, entry) do
    if inclusion_prompt?(state, :keys, entry) do
      grant_keys(state, entry)
    else
      {:error, :no_pending_challenge}
    end
  end

  defp dispatch(:node_add_dsk_set, state, entry) do
    if inclusion_prompt?(state, :dsk, entry) do
      accept_dsk(state, entry)
    else
      {:error, :no_pending_challenge}
    end
  end

  defp dispatch(:default_set, state, entry),
    do: begin_operation(state, entry, :reset, :set_default)

  defp dispatch(:failed_node_remove, state, entry) do
    begin_operation(state, entry, :failed_remove, :remove_failed_node,
      node_id: Command.param!(entry.command, :node_id)
    )
  end

  defp dispatch(:node_provisioning_set, state, entry) do
    tlv =
      NodeProvisioning.encode_meta_extensions(Command.param(entry.command, :meta_extensions, []))

    accept(state, entry, :add_provision, [dsk_binary(Command.param!(entry.command, :dsk)), tlv])
  end

  defp dispatch(:node_provisioning_delete, state, entry) do
    accept(state, entry, :delete_provision, [dsk_binary(Command.param(entry.command, :dsk))])
  end

  defp dispatch(:node_provisioning_get, state, entry) do
    begin_query(state, entry, :provision, :get_provision, [
      dsk_binary(Command.param!(entry.command, :dsk))
    ])
  end

  defp dispatch(:node_provisioning_list_iteration_get, state, entry) do
    begin_query(state, entry, :provision_iteration, :iter_get_provision, [
      seq(entry),
      Command.param!(entry.command, :remaining_counter)
    ])
  end

  defp dispatch(:dsk_get, state, entry) do
    with {:ok, dsk} <-
           state.api.control(state.controller, :public_dsk,
             a: if(Command.param!(entry.command, :add_mode) == :add, do: 1, else: 0)
           ) do
      report(state, entry, :dsk_report,
        add_mode: Command.param!(entry.command, :add_mode),
        dsk: DSK.new(dsk)
      )
    end
  end

  defp dispatch(:network_update_request, state, entry),
    do: begin_operation(state, entry, :network_update, :network_update)

  defp dispatch(:node_neighbor_update_request, state, entry),
    do:
      begin_operation(state, entry, :neighbor_update, :neighbor_update,
        node_id: Command.param!(entry.command, :node_id)
      )

  defp dispatch(:node_information_send, state, entry) do
    <<_seq, _reserved, destination, tx_options>> =
      NodeInformationSend.encode_params(nil, entry.command)

    begin_operation(state, entry, :nif, :send_nif, node_id: destination, tx_options: tx_options)
  end

  defp dispatch(_name, _state, _entry), do: {:error, :unsupported_backend_command}

  defp grant_keys(state, entry) do
    if Keyword.get(entry.command.params, :accept, true) do
      keys = Command.param!(entry.command, :granted_keys)

      keys =
        Enum.map(keys, fn
          :s2_access_control -> :s2_access
          key -> key
        end)

      accept_prompt(state, entry, :grant_inclusion_keys, [
        keys,
        [csa: Keyword.get(entry.command.params, :csa, false)]
      ])
    else
      reject_inclusion(state, entry)
    end
  end

  defp accept_dsk(state, entry) do
    cond do
      not Keyword.get(entry.command.params, :accept, true) ->
        reject_inclusion(state, entry)

      Command.param(entry.command, :input_dsk_length, 0) == 0 ->
        accept_prompt(state, entry, :accept_unauthenticated_dsk, [])

      Command.param(entry.command, :input_dsk_length, 0) == 2 ->
        <<fragment::16, _::binary>> = dsk_binary(Command.param!(entry.command, :input_dsk))
        accept_prompt(state, entry, :accept_authenticated_dsk, [fragment])

      true ->
        {:error, :unsupported_backend_option}
    end
  end

  defp report(state, entry, name, params) do
    with {:ok, command} <- Commands.create(name, [seq_number: seq(entry)] ++ params) do
      send(entry.pid, {:backend_report, entry.ref, command})
      {:ok, state}
    end
  end

  @native_events %{
    control_complete: :nif,
    network_update_request_status: :network_update,
    node_neighbor_update_status: :neighbor_update,
    inclusion_keys_report: :inclusion,
    inclusion_dsk_report: :inclusion,
    inclusion_status: :inclusion,
    node_remove_status: :exclusion,
    failed_node_remove_status: :failed_remove,
    set_default: :reset
  }

  def handle_event(state, :management_event, %{active: true} = fields) do
    Map.put(state, :native_operation, fields)
  end

  def handle_event(state, :management_event, %{active: false, operation_id: id} = fields) do
    state =
      if match?(%{operation_id: ^id}, state[:native_operation]),
        do: Map.put(state, :native_operation, nil),
        else: state

    case Enum.find(state.operations, fn {_, entry} -> entry[:operation_id] == id end) do
      {key, %{terminal: terminal} = entry} ->
        state = Backend.management_retired(state, key)

        if state[:fault],
          do: deliver_terminal(state, key, entry, {:error, state.fault}),
          else: deliver_terminal(state, key, entry, terminal)

      {_, _} ->
        Grizzly.Events.broadcast_event(:ready, false)
        Map.put(state, :fault, :missing_management_outcome)

      nil ->
        # Autonomous/unowned observations are not fabricated host completions.
        Map.put(state, :last_management, fields)
    end
  end

  def handle_event(state, event, fields) when is_map_key(@native_events, event) do
    key = Map.fetch!(@native_events, event)

    case state.operations[key] do
      %{operation_id: id} = owner
      when id == fields.operation_id and not is_map_key(owner, :terminal) ->
        owned_event(state, event, fields)

      _ ->
        state
    end
  end

  def handle_event(state, :provision_report, fields),
    do: provision_report(state, :provision, :node_provisioning_report, fields, [])

  def handle_event(state, :provision_iter_report, fields),
    do:
      provision_report(
        state,
        :provision_iteration,
        :node_provisioning_list_iteration_report,
        fields,
        remaining_count: fields.remaining
      )

  def handle_event(state, event, fields) when event in [:node_list_report, :node_info_report],
    do: Inventory.handle_event(state, event, fields)

  def handle_event(state, _event, _fields), do: state

  defp owned_event(state, :control_complete, %{operation: 4} = fields) do
    terminal = if fields.result == :success, do: :ack, else: {:error, :transmission_failed}
    put_in(state.operations[:nif][:terminal], terminal)
  end

  defp owned_event(state, :network_update_request_status, fields),
    do:
      finish(state, :network_update, :network_update_request_status,
        status:
          Map.get(
            %{0 => :done, 1 => :abort, 2 => :wait, 3 => :disabled, 4 => :overflow},
            fields[:status_code],
            if(fields.result == :success, do: :done, else: :abort)
          )
      )

  defp owned_event(state, :node_neighbor_update_status, %{status_code: 0x21}), do: state

  defp owned_event(state, :node_neighbor_update_status, fields),
    do:
      finish(state, :neighbor_update, :node_neighbor_update_status,
        status: if(fields.result == :success, do: :done, else: :failed),
        status_code: fields[:status_code]
      )

  defp owned_event(state, :inclusion_keys_report, fields) do
    state = put_in(state.operations[:inclusion].prompt, :keys)

    intermediate(state, :node_add_keys_report,
      csa: fields.request_csa,
      requested_keys: Security.byte_to_keys(fields.requested_keys_mask)
    )
  end

  defp owned_event(state, :inclusion_dsk_report, fields) do
    state = put_in(state.operations[:inclusion].prompt, :dsk)

    intermediate(state, :node_add_dsk_report,
      input_dsk_length: fields.reserved_dsk_len,
      dsk: NodeProvisioning.optional_binary_to_dsk(fields.dsk)
    )
  end

  defp owned_event(state, :inclusion_status, fields) do
    if Map.get(fields, :status) in [
         :done,
         :failed,
         :security_failed,
         :interview_done,
         :not_primary,
         :success,
         :error
       ] do
      status =
        case fields.status do
          s when s in [:done, :interview_done, :success] -> :done
          :security_failed -> :security_failed
          _ -> :failed
        end

      case inclusion_info(fields) do
        {:ok, info} ->
          finish(
            state,
            :inclusion,
            :node_add_status,
            [
              status: status,
              node_id: fields.node_id,
              cancelled?: fields[:cancelled] == true,
              status_code: fields[:status_code]
            ] ++
              Map.to_list(info)
          )

        {:error, :invalid_inclusion_event} ->
          # Keep native ownership reserved: malformed data is not a terminal outcome.
          Grizzly.Events.broadcast_event(:native_event, %{
            event: :native_error,
            fields: %{reason: :invalid_inclusion_event}
          })

          state
      end
    else
      state
    end
  end

  defp owned_event(state, :node_remove_status, fields) do
    finish(state, :exclusion, :node_remove_status,
      status: if(fields.result == :success, do: :done, else: :failed),
      node_id: fields.node_id,
      cancelled?: fields[:cancelled] == true,
      status_code: fields[:status_code]
    )
  end

  defp owned_event(state, :failed_node_remove_status, fields) do
    finish(state, :failed_remove, :failed_node_remove_status,
      status: if(fields.result == :success, do: :done, else: :failed_node_remove_fail),
      node_id: fields.node_id,
      status_code: fields[:status_code]
    )
  end

  defp owned_event(state, :set_default, fields) do
    case Backend.complete_reset(state, fields) do
      {:ok, state} ->
        finish(state, :reset, :default_set_complete,
          status: if(fields.result == :success, do: :done, else: :busy)
        )

      {:error, state} ->
        reject(state, :reset, :identity_recovery_required)
    end
  end

  defp owned_event(state, _event, _fields), do: state

  defp provision_report(state, key, name, fields, extra) do
    case provisioning_metadata(fields[:tlv] || <<>>) do
      {:ok, extensions} ->
        finish(
          state,
          key,
          name,
          [
            dsk: NodeProvisioning.optional_binary_to_dsk(fields.dsk),
            meta_extensions: extensions
          ] ++ extra
        )

      {:error, reason} ->
        Grizzly.Events.broadcast_event(:native_event, %{
          event: :native_error,
          fields: %{reason: reason, event: name}
        })

        # Get/iteration has delivered its terminal native callback. Metadata
        # failure is a query error, not a successful report or RF cancellation.
        if entry = state.operations[key],
          do: send(entry.pid, {:backend_rejected, entry.ref, reason})

        %{state | operations: Map.delete(state.operations, key)}
    end
  end

  defp provisioning_metadata(tlv) do
    {:ok, MetaExtension.parse(tlv)}
  rescue
    _ in [ArgumentError, FunctionClauseError, CaseClauseError, MatchError] ->
      {:error, :invalid_provisioning_metadata}
  end

  defp inclusion_info(
         %{
           node_id: node,
           properties1: properties,
           properties2: options,
           basic_device_class: basic,
           generic_device_class: generic,
           specific_device_class: specific,
           command_class_bytes: classes
         } = fields
       )
       when (node == 0 or node in 1..232 or node in 256..4000) and
              properties in 0..255 and options in 0..255 and basic in 0..255 and
              generic in 0..255 and specific in 0..255 and is_list(classes) do
    if valid_classes?(classes, 35) do
      generic_class = DeviceClasses.decode_generic(generic)

      {:ok,
       %{
         listening?: Bitwise.band(properties, 0x80) != 0,
         basic_device_class: DeviceClasses.decode_basic(basic),
         generic_device_class: generic_class,
         specific_device_class: DeviceClasses.decode_specific(generic_class, specific),
         command_classes:
           CommandClasses.command_class_list_from_binary(:erlang.list_to_binary(classes))
       }
       |> Map.merge(inclusion_security(fields))}
    else
      {:error, :invalid_inclusion_event}
    end
  end

  defp inclusion_info(_), do: {:error, :invalid_inclusion_event}

  # Report the actual granted keys, not the requested/approved keys. Missing
  # trailers must not masquerade as an explicitly unsecured inclusion.
  defp inclusion_security(%{granted_keys_mask: mask, kex_fail_code: code})
       when (mask in 0..7 or mask in 128..135) and code in 0..255 do
    fields = %{
      granted_keys: Security.byte_to_keys(mask),
      granted_keys_mask: mask,
      kex_fail_code: code
    }

    if code in [0, 1, 2, 3, 5, 6, 7, 8, 9, 10],
      do: Map.put(fields, :kex_fail_type, Security.failed_type_from_byte(code)),
      else: fields
  end

  defp inclusion_security(_), do: %{}

  defp valid_classes?([], _remaining), do: true

  defp valid_classes?([byte | rest], remaining) when byte in 0..255 and remaining > 0,
    do: valid_classes?(rest, remaining - 1)

  defp valid_classes?(_, _), do: false

  defp begin_query(state, entry, key, function, args) do
    if map_size(state.operations) != 0 or state[:native_operation] do
      {:error, :busy}
    else
      with :ok <- apply(state.api, function, [state.controller | args]),
           do: {:ok, put_in(state.operations[key], entry)}
    end
  end

  defp begin_operation(state, entry, key, function, opts \\ []) do
    if map_size(state.operations) != 0 or state[:native_operation] do
      {:error, :busy}
    else
      with :ok <- Backend.prepare_management(state, key),
           {:ok, id} <- start_native(state, key, function, opts) do
        owner = Map.merge(entry, %{operation_id: id, prompt: nil, stop: nil})
        {:ok, put_in(state.operations[key], owner)}
      end
    end
  end

  defp start_native(state, key, function, opts) do
    case state.api.management_start(state.controller, function, opts) do
      {:ok, _} = accepted ->
        accepted

      {:error, reason} = error
      when reason in [
             :busy,
             :maintenance_active,
             :unsupported_operation,
             :request_failed,
             :invalid_arguments
           ] ->
        # The wrapper returns maintenance_active before forwarding the command.
        # This is a definite non-submission, not an unknown controller outcome.
        with :ok <- Backend.management_rejected(state, key), do: error

      error ->
        error
    end
  end

  defp stop_operation(state, entry, key, _function) do
    case state.operations[key] do
      %{operation_id: id, stop: nil} = owner when not is_map_key(owner, :terminal) ->
        with :ok <- state.api.management_cancel(state.controller, id) do
          {:ok, put_in(state.operations[key].stop, entry)}
        end

      _ ->
        {:error, :busy}
    end
  end

  defp inclusion_prompt?(state, phase, entry) do
    case state.operations[:inclusion] do
      %{operation_id: id, prompt: ^phase, stop: nil, pid: pid} ->
        pid == entry.pid and Command.param(entry.command, :operation_id, id) == id

      _ ->
        false
    end
  end

  defp accept_prompt(state, entry, function, args) do
    with {:ok, state} <- accept(state, entry, function, args),
         do: {:ok, put_in(state.operations[:inclusion].prompt, nil)}
  end

  defp accept(state, entry, function, args) do
    if function in [:add_provision, :delete_provision] and
         (map_size(state.operations) != 0 or state[:native_operation]) do
      {:error, :busy}
    else
      accept_call(state, entry, function, args)
    end
  end

  defp accept_call(state, entry, function, args) do
    with :ok <- apply(state.api, function, [state.controller | args]) do
      send(entry.pid, {:backend_ack, entry.ref, entry.attempt, nil})
      {:ok, state}
    end
  end

  defp reject_inclusion(state, entry) do
    owner = state.operations[:inclusion]

    with :ok <- state.api.management_cancel(state.controller, owner.operation_id) do
      send(entry.pid, {:backend_ack, entry.ref, entry.attempt, nil})
      {:ok, put_in(state.operations[:inclusion].prompt, nil)}
    end
  end

  defp intermediate(state, name, params) do
    if entry = state.operations[:inclusion] do
      {:ok, command} =
        Commands.create(
          name,
          [seq_number: seq(entry), operation_id: entry.operation_id] ++ params
        )

      send(entry.pid, {:backend_intermediate, command})
    end

    state
  end

  defp finish(state, key, name, params) do
    if entry = state.operations[key] do
      params =
        if entry[:operation_id],
          do: [operation_id: entry.operation_id, operation_epoch: state[:epoch]] ++ params,
          else: params

      {:ok, command} = Commands.create(name, [seq_number: seq(entry)] ++ params)

      if entry[:operation_id],
        do: put_in(state.operations[key][:terminal], {:report, command}),
        else: deliver_terminal(state, key, entry, {:report, command})
    else
      state
    end
  end

  defp reject(state, key, reason), do: put_in(state.operations[key][:terminal], {:error, reason})

  defp deliver_terminal(state, key, entry, {:report, command}) do
    send(entry.pid, {:backend_report, entry.ref, command})
    if stop = entry[:stop], do: send(stop.pid, {:backend_stop_result, stop.ref, command})
    # Inclusion lifecycle outlives a logical request. If both waiters expired,
    # deliver the actual terminal outcome to the owning inclusion coordinator.
    if key in [:inclusion, :exclusion] and
         entry[:management_client] == Process.whereis(Grizzly.InclusionServer) and
         is_pid(entry[:management_client]) and not live_waiter?(state, entry) and
         not live_waiter?(state, entry[:stop]) do
      send(entry.management_client, {:grizzly, :report, Report.command(entry.node_id, command)})
    end

    retire(state, key, Command.param(command, :status, :complete))
  end

  defp deliver_terminal(state, key, entry, :ack) do
    send(entry.pid, {:backend_ack, entry.ref, entry.attempt, nil})
    retire(state, key, :success)
  end

  defp deliver_terminal(state, key, entry, {:error, reason}) do
    send(entry.pid, {:backend_rejected, entry.ref, reason})
    if stop = entry[:stop], do: send(stop.pid, {:backend_rejected, stop.ref, reason})
    retire(state, key, reason)
  end

  defp live_waiter?(_state, nil), do: false

  defp live_waiter?(state, entry) do
    is_integer(entry[:deadline_at]) and System.monotonic_time(:millisecond) < entry.deadline_at and
      Enum.any?(
        state[:pending] || [],
        &(&1.pid == entry.pid and &1.ref == entry.ref and &1.attempt == entry.attempt)
      )
  end

  defp retire(state, key, outcome) do
    entry = state.operations[key]
    state = %{state | operations: Map.delete(state.operations, key)}

    if entry[:operation_id] do
      Map.put(state, :last_management, %{
        operation_id: entry.operation_id,
        kind: key,
        outcome: outcome,
        active: false
      })
    else
      state
    end
  end

  defp seq(entry), do: Command.param(entry.command, :seq_number, 0)
  defp dsk_binary(pin) when is_integer(pin) and pin in 0..65535, do: <<pin::16>>
  defp dsk_binary(nil), do: <<>>
  defp dsk_binary(%DSK{raw: raw}), do: raw
  defp dsk_binary(binary) when is_binary(binary), do: binary
end
