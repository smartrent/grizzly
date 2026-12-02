defmodule Grizzly.Backends.Zwrap.Application do
  @moduledoc false
  alias Grizzly.Associations
  alias Grizzly.Backends.Zwrap.Capabilities
  alias Grizzly.UnsolicitedServer.ResponseHandler
  alias Grizzly.ZWave.Command
  alias Grizzly.ZWave.Commands

  # A decoder or a notification is not an implementation of an actuator command.
  @gets [
    :association_specific_group_get,
    :association_get,
    :association_groupings_get,
    :association_group_name_get,
    :association_group_info_get,
    :association_group_command_list_get,
    :multi_channel_association_groupings_get,
    :multi_channel_association_get
  ]
  @mutations [
    :association_set,
    :association_remove,
    :multi_channel_association_set,
    :multi_channel_association_remove
  ]

  def supervisable?(command),
    do: command.name in @mutations or notification?(command)

  def execute(node, %Command{name: name} = command, _snapshot, _scheme) when name in @gets do
    if Process.whereis(Associations) do
      association_query(node, command)
    else
      {:no_support, []}
    end
  end

  def execute(_node, %Command{name: name} = command, snapshot, scheme)
      when name in [:version_get, :version_command_class_get, :manufacturer_specific_get] do
    with {:ok, info} <- Capabilities.query(snapshot),
         {:ok, report} <- Capabilities.report(info, command, scheme) do
      {:success, [send: report]}
    else
      _ -> {:no_support, []}
    end
  end

  def execute(_node, %Command{name: name} = command, _snapshot, _scheme)
      when name in @mutations do
    group = Command.param!(command, :grouping_identifier)
    nodes = Command.param!(command, :nodes)

    endpoint_params = Command.param(command, :node_endpoints, [])
    endpoints = for ep <- endpoint_params, do: {ep[:node], ep[:endpoint]}

    valid =
      Enum.all?(nodes ++ endpoints, &valid_destination?/1) and
        Enum.all?(endpoint_params, &(&1[:bit_address] == 0))

    result =
      cond do
        not valid ->
          :error

        name in [:association_set, :multi_channel_association_set] and group == 1 and
            nodes ++ endpoints != [] ->
          Associations.save_exact(1, nodes ++ endpoints)

        name in [:association_remove, :multi_channel_association_remove] and group in [0, 1] ->
          remove(group, nodes ++ endpoints)

        true ->
          :error
      end

    {if(result == :ok, do: :success, else: :fail), []}
  end

  def execute(node, command, _snapshot, _scheme) do
    if notification?(command) do
      if command.name == :wake_up_notification,
        do: Grizzly.Storage.put_node_last_awake(node, DateTime.utc_now())

      {:success, [notify: command]}
    else
      {:no_support, [notify: command]}
    end
  end

  defp association_query(_node, %{name: name})
       when name in [:association_get, :multi_channel_association_get] do
    {capacity, stored} = Associations.group_snapshot(1)

    if capacity in 1..255 and length(stored) <= capacity and
         Enum.all?(stored, &valid_destination?/1) do
      multi? = name == :multi_channel_association_get
      destinations = if multi?, do: stored, else: Enum.filter(stored, &is_integer/1)
      chunks = if destinations == [], do: [[]], else: Enum.chunk_every(destinations, 64)

      reports =
        chunks
        |> Enum.with_index()
        |> Enum.map(fn {chunk, index} ->
          {:send, association_report(multi?, chunk, capacity, length(chunks) - index - 1)}
        end)

      {:success, reports}
    else
      {:fail, []}
    end
  end

  defp association_query(_node, %{name: :association_group_command_list_get}) do
    # No outbound lifeline reset-notification workflow exists on this backend.
    {:success,
     [send: Commands.create!(:association_group_command_list_report, group_id: 1, commands: [])]}
  end

  defp association_query(node, command),
    do: {:success, ResponseHandler.local_application_actions(node, command)}

  defp association_report(multi?, chunk, capacity, remaining) do
    {nodes, endpoints} = Enum.split_with(chunk, &is_integer/1)

    params = [
      grouping_identifier: 1,
      max_nodes_supported: capacity,
      reports_to_follow: remaining,
      nodes: nodes
    ]

    if multi? do
      endpoints = for {node, ep} <- endpoints, do: [node: node, endpoint: ep, bit_address: 0]
      Commands.create!(:multi_channel_association_report, params ++ [node_endpoints: endpoints])
    else
      Commands.create!(:association_report, params)
    end
  end

  defp valid_destination?(node) when is_integer(node), do: node in 1..232
  defp valid_destination?({node, endpoint}), do: node in 1..232 and endpoint in 0..127
  defp valid_destination?(_), do: false

  defp remove(0, []), do: Associations.delete_all()
  defp remove(0, nodes), do: Associations.delete_nodes_from_all_groupings(nodes)
  defp remove(1, []), do: Associations.delete_all_nodes_from_grouping(1)
  defp remove(1, nodes), do: Associations.delete_nodes_from_grouping(1, nodes)

  defp notification?(command) do
    name = Atom.to_string(command.name)
    String.ends_with?(name, ["_report", "_notification"])
  end
end
