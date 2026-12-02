defmodule Grizzly.Backends.Zwrap.Application do
  @moduledoc false
  alias Grizzly.Associations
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

  def execute(node, %Command{name: name} = command) when name in @gets do
    {:success, ResponseHandler.local_application_actions(node, command)}
  end

  def execute(_node, %Command{name: :version_command_class_get} = command) do
    # Do not infer implemented versions from the decoder inventory. The native
    # NIF/Version contract is deliberately conservative until configured jointly.
    versions = %{security: 1, security_2: 1, crc_16_encap: 1, transport_service: 2}
    version = Map.get(versions, Command.param!(command, :command_class), 0)

    {:ok, report} =
      Commands.create(:version_command_class_report,
        command_class: Command.param!(command, :command_class),
        version: version
      )

    {:success, [send: report]}
  end

  def execute(_node, %Command{name: name} = command) when name in @mutations do
    group = Command.param!(command, :grouping_identifier)
    nodes = Command.param!(command, :nodes)

    endpoints =
      for ep <- Command.param(command, :node_endpoints, []),
          do: {Keyword.fetch!(ep, :node), Keyword.fetch!(ep, :endpoint)}

    result =
      cond do
        name in [:association_set, :multi_channel_association_set] and group == 1 ->
          Associations.save(1, nodes ++ endpoints)

        name in [:association_remove, :multi_channel_association_remove] and group in [0, 1] ->
          remove(group, nodes ++ endpoints)

        true ->
          :error
      end

    {if(result == :ok, do: :success, else: :fail), []}
  end

  def execute(node, command) do
    if notification?(command) do
      if command.name == :wake_up_notification,
        do: Grizzly.Storage.put_node_last_awake(node, DateTime.utc_now())

      {:success, [notify: command]}
    else
      {:no_support, [notify: command]}
    end
  end

  defp remove(0, []), do: Associations.delete_all()
  defp remove(0, nodes), do: Associations.delete_nodes_from_all_groupings(nodes)
  defp remove(1, []), do: Associations.delete_all_nodes_from_grouping(1)
  defp remove(1, nodes), do: Associations.delete_nodes_from_grouping(1, nodes)

  defp notification?(command) do
    name = Atom.to_string(command.name)
    String.ends_with?(name, ["_report", "_notification"])
  end
end
