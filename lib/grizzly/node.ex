defmodule Grizzly.Node do
  @moduledoc """
  Functions for working directly with a Z-Wave node
  """

  alias Grizzly.RecoveryQuery
  alias Grizzly.Report
  alias Grizzly.SeqNumber
  alias Grizzly.VirtualDevices
  alias Grizzly.ZWave
  alias Grizzly.ZWave.Command
  alias Grizzly.ZWave.CommandClasses.NetworkManagementInstallationMaintenance, as: NMIM

  @type id :: non_neg_integer()

  @type lifeline_opts :: {:controller_id, ZWave.node_id()} | {:extra_node_ids, [ZWave.node_id()]}

  @typedoc """
  Options to use when getting device info.

  * `:force_update` - Ask the controller backend to refresh the device's cached
    information. By default this is `false`.
  * `:max_age` - Maximum cache age as `2^n` minutes (`1..14`), `:infinity`
    for cached-only, or `:force_update`. Defaults to five (32 minutes).
  """
  @type info_opt() :: {:force_update, boolean()} | {:max_age, 1..14 | :infinity | :force_update}

  @type opt() :: {:seq_number, integer()} | {:timeout, non_neg_integer()}

  @doc """
  Get the information for a node by its id

  The response to this command is the `NodeInfoCachedReport` command.
  With Zwrap, `:unknown` means the native directory has no information; it
  does not prove that the NCP has no such member. Native `:interview_complete?` distinguishes a completed cached interview
  from partial data, independently of radio health. Partial or unknown results
  do not replace completed application storage.
  """
  @spec get_info(ZWave.node_id() | VirtualDevices.id(), [info_opt() | opt()]) ::
          Grizzly.send_command_response()
  def get_info(node_id, opts \\ [])

  def get_info({:virtual, _} = node_id, opts) do
    seq_number = opts[:seq_number] || SeqNumber.get_and_inc()
    send_command_opts = Keyword.drop(opts, [:seq_number])

    params = [
      seq_number: seq_number,
      node_id: node_id
    ]

    Grizzly.send_command(node_id, :node_info_cached_get, params, send_command_opts)
  end

  def get_info(node_id, opts) do
    {info_opts, send_command_opts} = Keyword.split(opts, [:seq_number, :max_age, :force_update])
    seq_number = info_opts[:seq_number] || SeqNumber.get_and_inc()
    max_age = info_get_max_age(info_opts)

    # we set the timeout to default to 30 seconds because Z-Wave will have to
    # do the node interrogation flow again. In cases where using the cache is
    # ok, the response is immediate.
    send_command_opts = Keyword.put_new(send_command_opts, :timeout, 30_000)

    params = [
      seq_number: seq_number,
      node_id: node_id,
      max_age: max_age
    ]

    with {:ok, %Grizzly.Report{command: %Command{name: :node_info_cached_report} = cmd} = report} <-
           Grizzly.send_command(:gateway, :node_info_cached_get, params, send_command_opts) do
      if Grizzly.Backend.zwrap?() do
        # Unknown/partial native cache data must not replace a prior completed
        # interview. The native RD remains the interview owner.
        if Command.param!(cmd, :status) == :ok and Command.param!(cmd, :interview_complete?) do
          Grizzly.Storage.put_node_info(Command.param!(cmd, :node_id), cmd,
            overwrite_command_classes: true
          )
        end
      else
        Grizzly.Storage.put_node_info(node_id, cmd)
      end

      {:ok, report}
    end
  end

  @doc """
  Get a node description suitable for recovering an application device.

  Unlike the raw `get_info/2` diagnostic, a partial native interview is an
  explicit pending result. A complete offline description retains its actual
  health status. A known failed-security member returns a description with
  no usable command classes and `security_state: :failed`. Known current
  grants are returned as names, not native bit masks. Missing evidence is not
  inferred as an unsecured node or historical inclusion success.

  Defaults to cache-only; an explicit refresh uses the normal backend policy.
  Legacy reports retain their existing description semantics and don't claim
  completion or security metadata that their reports cannot establish.
  """
  @spec get_description(ZWave.node_id() | VirtualDevices.id(), keyword()) ::
          Grizzly.send_command_response()
  def get_description(node_id, opts \\ []) do
    opts = Keyword.put_new(opts, :max_age, :infinity)

    if Grizzly.Backend.zwrap?() and not match?({:virtual, _}, node_id) do
      native_description(node_id, opts)
    else
      get_info(node_id, opts)
    end
  end

  defp native_description(node_id, opts) do
    deadline = RecoveryQuery.deadline(opts)

    with {:ok, context} <- RecoveryQuery.context(),
         {:ok, query_opts} <- RecoveryQuery.options(opts, deadline),
         {:ok, %Report{type: :command, status: :complete, command: command} = report} <-
           get_info(node_id, query_opts),
         {:ok, command} <- recovery_description(command),
         {:ok, list_opts} <- RecoveryQuery.options(opts, deadline),
         {:ok, members} <- Grizzly.Network.current_members(context.controller_id, list_opts),
         :ok <- RecoveryQuery.unchanged(context, deadline),
         true <- Command.param!(command, :node_id) in members do
      {:ok, %{report | command: command}}
    else
      false -> {:error, :node_unknown}
      {:ok, %Report{type: :timeout}} = timeout -> timeout
      {:error, _} = error -> error
      _ -> {:error, :node_info_unavailable}
    end
  end

  defp recovery_description(%Command{params: params} = command) do
    cond do
      params[:status] == :unknown ->
        {:error, :node_unknown}

      params[:security_failed?] == true ->
        {:ok,
         %{
           command
           | params:
               Keyword.merge(params,
                 security_state: :failed,
                 granted_keys: nil,
                 command_classes: []
               )
         }}

      params[:interview_complete?] != true ->
        {:error, :interview_pending}

      params[:granted_keys_mask] in 0..7 or params[:granted_keys_mask] in 128..135 ->
        keys = ZWave.Security.byte_to_keys(params[:granted_keys_mask])

        {:ok,
         %{command | params: Keyword.merge(params, security_state: :known, granted_keys: keys)}}

      true ->
        {:error, :security_metadata_unavailable}
    end
  end

  defp info_get_max_age(info_opt) do
    cond do
      info_opt[:force_update] -> :force_update
      info_opt[:max_age] -> info_opt[:max_age]
      # if the caller does not want to force a cache update this default
      # allowing records up to 32 minutes old. This is calculated at the Z-Wave
      # level as 2^5.
      true -> 5
    end
  end

  @doc """
  Get a node's dsk.

  The response to this command is the `DSKReport` command

  Sending this command with `:gateway` will always go to your Z-Wave controller
  """
  @spec get_dsk(ZWave.node_id() | :gateway, :add | :learn, [Grizzly.command_opt()]) ::
          Grizzly.send_command_response()
  def get_dsk(node_id, add_mode, opts \\ []) do
    Grizzly.send_command(
      node_id,
      :dsk_get,
      [add_mode: add_mode, seq_number: SeqNumber.get_and_inc()],
      opts
    )
  end

  @doc """
  Set lifeline association for the node

  The lifeline associated is used to report events that happen at the Z-Wave
  device level back to the Z-Wave controller. For example, if you turn on a
  light and want to be notified, the device will need to have it's lifeline
  association set.

  Opts:

    * `:controller_id` - the idea of the main controller to send lifeline
      reports to (defaults to `1`)
    * `:extra_node_ids` - any extra nodes to set add to the association
      group
  """
  @spec set_lifeline_association(ZWave.node_id() | VirtualDevices.id(), [lifeline_opts()]) ::
          Grizzly.send_command_response()
  def set_lifeline_association(node_id, opts \\ []) do
    controller_id = Keyword.get_lazy(opts, :controller_id, &Grizzly.Backend.controller_id/0)
    extra_node_ids = Keyword.get(opts, :extra_node_ids, [])
    nodes = [controller_id | extra_node_ids]

    Grizzly.send_command(node_id, :association_set, grouping_identifier: 0x01, nodes: nodes)
  end

  @doc """
  Get the lifeline association group for a node.
  """
  @spec get_lifeline_association(ZWave.node_id() | VirtualDevices.id()) ::
          Grizzly.send_command_response()
  def get_lifeline_association(node_id) do
    Grizzly.send_command(node_id, :association_get, grouping_identifier: 0x01)
  end

  @doc """
  Gets a node's statistics from Z/IP Gateway.
  """
  @spec get_statistics(ZWave.node_id() | VirtualDevices.id()) ::
          {:ok, NMIM.statistics()} | {:error, any()}
  def get_statistics(node_id) do
    with {:ok, %Report{command: %Command{} = cmd}} <-
           Grizzly.send_command(:gateway, :statistics_get, node_id: node_id),
         stats when is_list(stats) <- Command.param(cmd, :statistics) do
      {:ok, stats}
    else
      nil ->
        {:error, :unavailable}

      {_, %Grizzly.Report{type: :timeout}} ->
        {:error, :timeout}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
