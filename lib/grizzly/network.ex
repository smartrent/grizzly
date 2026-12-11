defmodule Grizzly.Network do
  @moduledoc """
  Module for working with the Z-Wave network
  """

  alias Grizzly.Associations
  alias Grizzly.Connections
  alias Grizzly.RecoveryQuery
  alias Grizzly.Report
  alias Grizzly.SeqNumber
  alias Grizzly.VirtualDevices
  alias Grizzly.ZWave
  alias Grizzly.ZWave.Command

  @typedoc """
  Options for when you want to reset the device

  - `:notify` - if the flag is set to true this will try to notify any node that
    is part of the lifeline association group (default `true`)
  """
  @type reset_opt() :: {:notify, boolean()}

  @type opt() :: {:node_id, ZWave.node_id()} | {:seq_number, integer()}

  @doc """
  Get a list of node ids from the Z-Wave network

  Just because a node id might be in the list does not mean the node is on the
  network. A device might have been reset or unpaired from the controller with
  out the controller knowing. However, in most use cases this shouldn't be an
  issue. With Zwrap, the report comes from the NCP rather than the resource
  directory; inspect `:status` (`:latest` or `:outdated`) for list freshness.

  Options

    * `:node_id` - If your controller is part of another controller's network
      you might want to issue network commands to that controller. By default
      this option will chose your controller.
  """
  @spec get_node_ids([opt()]) :: Grizzly.send_command_response()
  def get_node_ids(opts \\ []) do
    {param_opts, send_command_opts} = Keyword.split(opts, [:seq_number, :node_id])
    seq_number = param_opts[:seq_number] || SeqNumber.get_and_inc()
    node_id = node_id_from_opts(param_opts)

    Grizzly.send_command(node_id, :node_list_get, [seq_number: seq_number], send_command_opts)
  end

  @doc """
  Gets all the node ids both from the Z-Wave network and any virtual nodes

  If everything is okay the response will be `{:ok, list_of_node_ids}` where the
  list of node ids will be a combination of actual Z-Wave devices and virtual
  device ids.
  """
  @doc since: "3.0.0"
  @spec get_all_node_ids([opt()]) ::
          {:ok, [ZWave.node_id() | VirtualDevices.id()]} | {:error, Grizzly.send_command_error()}
  def get_all_node_ids(opts \\ []) do
    case get_node_ids(opts) do
      {:ok, %Report{type: :command, status: :complete, command: node_id_list}} ->
        zwave_node_ids = Command.param!(node_id_list, :node_ids)
        virtual_node_ids = VirtualDevices.list_nodes()
        {:ok, Enum.uniq(zwave_node_ids ++ virtual_node_ids)}

      {:ok, %Report{type: :timeout}} ->
        {:error, :timeout}

      error ->
        error
    end
  end

  @doc """
  Observe a fresh controller inventory for application recovery.

  On the native backend, the local controller description must also be usable.
  This does not wait for every remote member to be interviewed or reachable.
  Virtual members come from the actual local registry. This is an observation,
  not a lease on the network or evidence of application device readiness.
  """
  @spec recovery_inventory(keyword()) :: {:ok, map()} | {:error, term()}
  def recovery_inventory(opts \\ []) do
    deadline = RecoveryQuery.deadline(opts)

    with {:ok, context} <- RecoveryQuery.context(),
         {:ok, query_opts} <- RecoveryQuery.options(opts, deadline),
         :ok <- recovery_local_description(context.controller_id, query_opts),
         {:ok, list_opts} <- RecoveryQuery.options(opts, deadline),
         {:ok, members} <- current_members(context.controller_id, list_opts),
         :ok <- RecoveryQuery.unchanged(context, deadline) do
      {:ok,
       %{
         controller_id: context.controller_id,
         node_ids: Enum.uniq(members ++ VirtualDevices.list_nodes())
       }}
    end
  end

  defp recovery_local_description(id, opts) do
    if Grizzly.Backend.zwrap?() do
      case Grizzly.Node.get_info(
             id,
             opts |> Keyword.delete(:force_update) |> Keyword.put(:max_age, :infinity)
           ) do
        {:ok, %Report{type: :command, status: :complete, command: command}} ->
          if command.params[:node_id] == id and command.params[:status] == :ok and
               command.params[:interview_complete?] == true,
             do: :ok,
             else: {:error, :interview_pending}

        {:error, _} = error ->
          error

        _ ->
          {:error, :node_info_unavailable}
      end
    else
      :ok
    end
  end

  @doc false
  def current_members(controller_id, opts) do
    case get_node_ids(Keyword.drop(opts, [:node_id, :max_age, :force_update])) do
      {:ok,
       %Report{
         type: :command,
         status: :complete,
         command: %{name: :node_list_report, params: params}
       }} ->
        cond do
          params[:status] != :latest ->
            {:error, :inventory_outdated}

          params[:controller_id] != controller_id ->
            {:error, :controller_changed}

          not is_list(params[:node_ids]) or controller_id not in params[:node_ids] ->
            {:error, :inventory_unavailable}

          true ->
            {:ok, params[:node_ids]}
        end

      {:error, _} = error ->
        error

      _ ->
        {:error, :inventory_unavailable}
    end
  end

  @doc """
  Reset the Z-Wave controller

  This command takes a few seconds to run.

  Options

    * `:node_id` - If your controller is part of another controller's network
      you might want to issue network commands to that controller. By default
      this option will chose your controller.
    * `:notify` - Whether to notify the nodes in the lifeline association group
      that the controller is being reset. Used primarily to disable this behavior
      in unit tests. Default `true`.
    * `:associations_server` - Which associations server to use for notifications
      and to clear after a successful reset. Defaults to `Grizzly.Associations`.
  """
  @spec reset_controller([reset_opt() | opt()]) :: Grizzly.send_command_response()
  def reset_controller(opts \\ []) do
    maybe_notify_reset(opts)

    # close all the connections before resetting the controller. It's okay
    # to blindly close all connections because when we send the command to
    # the controller Grizzly will automatically reconnect to the controller
    # at that point in time. We do this because the connections to the Z-Wave
    # devices are still reachable after being removed and we will still be
    # sending keep alive messages when we don't need to and will have
    # unnecessary connections hanging out just taking up resources.
    :ok = Connections.close_all()

    seq_number = SeqNumber.get_and_inc()
    node_id = node_id_from_opts(opts)

    # Changed timeout from 10s because doing a Z-Wave reset can take a few seconds longer than 10s.
    # 60s is more than enough time.
    case Grizzly.send_command(node_id, :default_set, [seq_number: seq_number], timeout: 60_000) do
      {:ok,
       %Report{
         type: :command,
         status: :complete,
         command: %Command{name: :default_set_complete} = command
       }} = response ->
        if Command.param(command, :status) == :done do
          # Native completion owns storage reconciliation even if the caller
          # timed out. Legacy callers still clear on confirmed success here.
          unless Grizzly.Backend.zwrap?(), do: Grizzly.Storage.delete_all()
          associations_server = Keyword.get(opts, :associations_server, Grizzly.Associations)

          if GenServer.whereis(associations_server) != nil and
               (not Grizzly.Backend.zwrap?() or associations_server != Grizzly.Associations),
             do: Associations.delete_all(associations_server)
        end

        response

      other ->
        other
    end
  end

  @doc """
  Delete a node from the network's provisioning list via the node's DSK

  Options

    * `:node_id` - If your controller is part of another controller's network
      you might want to issue network commands to that controller. By default
      this option will chose your controller.
  """
  @spec delete_node_provisioning(Grizzly.ZWave.DSK.t(), [opt()]) ::
          Grizzly.send_command_response()
  def delete_node_provisioning(dsk, opts \\ []) do
    {param_opts, send_command_opts} = Keyword.split(opts, [:seq_number, :node_id])
    seq_number = param_opts[:seq_number] || SeqNumber.get_and_inc()
    node_id = node_id_from_opts(param_opts)

    Grizzly.send_command(
      node_id,
      :node_provisioning_delete,
      [seq_number: seq_number, dsk: dsk],
      send_command_opts
    )
  end

  @doc """
  Get the nodes provisioning list information via the node's DSK

  Options

    * `:node_id` - If your controller is part of another controller's network
      you might want to issue network commands to that controller. By default
      this option will chose your controller.
  """
  @spec get_node_provisioning(Grizzly.ZWave.DSK.t(), [opt()]) ::
          Grizzly.send_command_response()
  def get_node_provisioning(dsk, opts \\ []) do
    {param_opts, send_command_opts} = Keyword.split(opts, [:seq_number, :node_id])
    seq_number = param_opts[:seq_number] || SeqNumber.get_and_inc()
    node_id = node_id_from_opts(param_opts)

    Grizzly.send_command(
      node_id,
      :node_provisioning_get,
      [seq_number: seq_number, dsk: dsk],
      send_command_opts
    )
  end

  @doc """
  A node to the network provisioning list

  Options

    * `:node_id` - If your controller is part of another controller's network
      you might want to issue network commands to that controller. By default
      this option will chose your controller.
  """
  @spec set_node_provisioning(
          Grizzly.ZWave.DSK.t(),
          [Grizzly.ZWave.SmartStart.MetaExtension.extension()],
          [opt()]
        ) :: Grizzly.send_command_response()
  def set_node_provisioning(dsk, meta_extensions, opts \\ []) do
    {param_opts, send_command_opts} = Keyword.split(opts, [:seq_number, :node_id])
    seq_number = param_opts[:seq_number] || SeqNumber.get_and_inc()
    node_id = node_id_from_opts(param_opts)

    Grizzly.send_command(
      node_id,
      :node_provisioning_set,
      [seq_number: seq_number, dsk: dsk, meta_extensions: meta_extensions],
      send_command_opts
    )
  end

  @doc """
  Add a long range device to the provisioning list
  """
  @spec add_long_range_device(Grizzly.ZWave.DSK.t(), [opt()]) :: Grizzly.send_command_response()
  def add_long_range_device(dsk, opts \\ []) do
    extensions = [
      bootstrapping_mode: :long_range,
      smart_start_inclusion_setting: :pending,
      advanced_joining: [:s2_access_control, :s2_authenticated]
    ]

    set_node_provisioning(dsk, extensions, opts)
  end

  @doc """
  List all the nodes on the provisioning list

  Options

    * `:node_id` - If your controller is part of another controller's network
      you might want to issue network commands to that controller. By default
      this option will chose your controller.
  """
  @spec list_node_provisionings(integer(), [opt()]) :: Grizzly.send_command_response()
  def list_node_provisionings(remaining_counter, opts \\ []) do
    {param_opts, send_command_opts} = Keyword.split(opts, [:seq_number, :node_id])
    seq_number = param_opts[:seq_number] || SeqNumber.get_and_inc()
    node_id = node_id_from_opts(param_opts)

    Grizzly.send_command(
      node_id,
      :node_provisioning_list_iteration_get,
      [seq_number: seq_number, remaining_counter: remaining_counter],
      send_command_opts
    )
  end

  @doc """
  Remove a (presumably) failed node

  Options

    * `:node_id` - If your controller is part of another controller's network
      you might want to issue network commands to that controller. By default
      this option will chose your controller.
  """
  @spec remove_failed_node([opt()]) ::
          Grizzly.send_command_response()
  def remove_failed_node(opts \\ []) do
    {param_opts, send_command_opts} = Keyword.split(opts, [:seq_number, :node_id])
    seq_number = param_opts[:seq_number] || SeqNumber.get_and_inc()
    node_id = node_id_from_opts(param_opts)

    Grizzly.send_command(
      :gateway,
      :failed_node_remove,
      [seq_number: seq_number, node_id: node_id],
      send_command_opts
    )
  end

  @doc """
  Get the list of ids of all failed nodes.

  With Zwrap this uses persisted resource-directory health and interview
  facts, restricted to the most recent authoritative NCP membership sample.
  Missing or incomplete health information is not a new failure decision.
  Use `:failed_node_list_get` directly for separate operational, interview,
  and unclassified ID lists. The query can return `:busy` or
  `:inventory_outdated` instead of a misleading empty result.
  """
  @spec report_failed_node_ids([opt()]) :: {:ok, [Grizzly.ZWave.node_id()]} | {:error, atom}
  def report_failed_node_ids(opts \\ []) do
    {param_opts, send_command_opts} = Keyword.split(opts, [:seq_number, :node_id])
    seq_number = param_opts[:seq_number] || SeqNumber.get_and_inc()
    node_id = node_id_from_opts(param_opts)

    case Grizzly.send_command(
           node_id,
           :failed_node_list_get,
           [seq_number: seq_number],
           send_command_opts
         ) do
      {:ok,
       %Grizzly.Report{
         command: %Grizzly.ZWave.Command{
           name: :failed_node_list_report,
           params: params
         },
         status: :complete
       }} ->
        {:ok, Keyword.fetch!(params, :node_ids)}

      {:ok, %Grizzly.Report{type: :timeout}} ->
        {:error, :timeout}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Request a node to perform a neighbor update operation.
  """
  @spec node_neighbor_update_request(Grizzly.node_id(), [Grizzly.command_opt()]) ::
          Grizzly.send_command_response()
  def node_neighbor_update_request(node_id, opts \\ []) do
    Grizzly.send_command(
      :gateway,
      :node_neighbor_update_request,
      [node_id: node_id, seq_number: SeqNumber.get_and_inc()],
      opts
    )
  end

  @doc """
  Request a network update from another controller. This is a no-op if this is
  the network's primary controller.

  ### Options

    * `:node_id` - If your controller is part of another controller's network
      you might want to issue network commands to that controller. By default
      this option will chose your controller.
  """
  @spec request_network_update([opt()]) ::
          Grizzly.send_command_response()
  def request_network_update(opts \\ []) do
    {param_opts, send_command_opts} = Keyword.split(opts, [:seq_number, :node_id])
    seq_number = param_opts[:seq_number] || SeqNumber.get_and_inc()
    node_id = node_id_from_opts(param_opts)

    Grizzly.send_command(
      node_id,
      :network_update_request,
      [seq_number: seq_number],
      send_command_opts
    )
  end

  defp node_id_from_opts(opts) do
    Keyword.get(opts, :node_id, :gateway)
  end

  defp maybe_notify_reset(opts) do
    server = Keyword.get(opts, :associations_server, Grizzly.Associations)

    with true <- Keyword.get(opts, :notify, true),
         %Associations.Association{node_ids: nodes} <- Associations.get(server, 1) do
      Enum.each(nodes, fn
        {node_id, endpoint} ->
          Grizzly.send_command(node_id, :device_reset_locally_notification, [],
            destination: endpoint
          )

        node_id ->
          Grizzly.send_command(node_id, :device_reset_locally_notification)
      end)
    else
      _ -> :ok
    end
  end
end
