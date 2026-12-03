defmodule Grizzly.Backends.Zwrap do
  @moduledoc """
  Direct Z-Wave controller backend. Owns one process-isolated Zwrap controller.

  Grizzly command handlers run before Z/IP encapsulation. This backend translates
  local controller commands to the public Zwrap API; device commands are sent as
  raw command-class bytes. See `docs/backends.md` for capabilities and limitations.
  """
  use GenServer

  alias Grizzly.Backends.Zwrap.Capabilities
  alias Grizzly.Backends.Zwrap.Connection, as: NativeConnection
  alias Grizzly.Backends.Zwrap.Deadline
  alias Grizzly.Backends.Zwrap.Directory
  alias Grizzly.Backends.Zwrap.Inventory
  alias Grizzly.Backends.Zwrap.Management
  alias Grizzly.Backends.Zwrap.Receiver
  alias Grizzly.Backends.Zwrap.Statistics
  alias Grizzly.ZWave

  require Grizzly.NodeId
  require Logger

  @spec start_link(Grizzly.Options.t()) :: GenServer.on_start()
  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @doc "Whether the native controller finished initialization."
  @spec ready?() :: boolean()
  def ready?() do
    GenServer.call(__MODULE__, :ready?)
  catch
    :exit, _ -> false
  end

  @doc "The owned controller, for core operations with no Grizzly equivalent."
  @spec controller() :: GenServer.server()
  def controller(), do: GenServer.call(__MODULE__, :controller)

  @doc "Actual controller identity and negotiated payload capacity."
  def identity(), do: GenServer.call(__MODULE__, :identity)

  @doc false
  def register_session(node, endpoint, commands),
    do: GenServer.call(__MODULE__, {:session, node, endpoint, commands})

  @doc false
  def directory_options(), do: GenServer.call(__MODULE__, :directory_options)

  @doc false
  def submit(node_id, command, ref, attempt, opts) do
    GenServer.call(
      __MODULE__,
      {:submit, node_id, command, ref, attempt, Deadline.ensure(opts)},
      30_000
    )
  catch
    :exit, _ -> {:error, :backend_down}
  end

  @doc false
  def renew_session(), do: GenServer.call(__MODULE__, :renew_session)

  @doc false
  def release_session(pid), do: GenServer.cast(__MODULE__, {:release_session, pid})

  @doc false
  def release(pid, ref), do: GenServer.cast(__MODULE__, {:release, pid, ref})

  @doc false
  def receive_snapshot(), do: GenServer.call(__MODULE__, :receive_snapshot)

  @doc false
  def children(options) do
    [
      Statistics,
      Receiver,
      {__MODULE__, options},
      %{id: Directory, start: {__MODULE__, :start_directory, []}}
    ]
  end

  @doc false
  def post_children(_), do: []
  @doc false
  def start_directory(), do: Directory.start_link(directory_options())
  @doc false
  def connection_spec(node, opts) do
    if Keyword.get(opts, :mode) == :binary do
      {:error, :unsupported_backend_operation}
    else
      {:ok, NativeConnection.child_spec(node, Keyword.put_new(opts, :owner, self()))}
    end
  end

  @doc false
  def zipgateway_operation(_), do: {:error, :unsupported_backend_operation}
  @doc false
  def controller_id(), do: identity().controller_id

  @doc "Current Home ID in the same uppercase hexadecimal form as the legacy facade."
  def home_id() do
    GenServer.call(__MODULE__, :home_id)
  catch
    :exit, _ -> nil
  end

  @doc "Export assigned network keys to the caller only, never to event subscribers."
  def network_keys() do
    GenServer.call(__MODULE__, :network_keys)
  catch
    :exit, _ -> nil
  end

  @doc false
  def zniffer_network_keys() do
    GenServer.call(__MODULE__, :zniffer_network_keys)
  catch
    :exit, _ -> nil
  end

  @doc false
  def listening_mode(node) when Grizzly.NodeId.is_virtual_node_id(node),
    do: {:ok, :always_listening}

  def listening_mode(node) do
    case Directory.get_node(node) do
      {:ok, %{mode: flags}} ->
        mode =
          case flags[:mode] do
            :always_listening -> :always_listening
            :flirs -> :frequently_listening
            mode when mode in [:wakeup, :wakeup_firmware_upgrade] -> :wakeup
            _ -> :unknown
          end

        {:ok, mode}

      _ ->
        nil
    end
  catch
    :exit, _ -> nil
  end

  defp initialization_options(options, opts) do
    top = options |> Map.take(Zwrap.InitSettings.keys()) |> Enum.to_list()
    requested = Zwrap.InitSettings.from_options!(top)
    nested = Zwrap.InitSettings.from_options!(opts)

    for {key, value} <- requested, Map.has_key?(nested, key), nested[key] != value do
      raise ArgumentError, "conflicting Grizzly/Zwrap initialization setting: #{key}"
    end

    Keyword.merge(
      Keyword.drop(opts, Zwrap.InitSettings.keys()),
      Map.to_list(Map.merge(requested, nested))
    )
  end

  @impl GenServer
  def init(options) do
    {api, opts} = Keyword.pop(options.zwrap_options, :api, Zwrap)

    if Keyword.get(opts, :mailbox_options, []) != [] do
      raise ArgumentError,
            "mailbox_options are no longer supported; the native core owns mailbox policy"
    end

    opts = Keyword.delete(opts, :mailbox_options)
    opts = Keyword.put_new(opts, :serial_port, options.serial_port)
    opts = initialization_options(options, opts)
    opts = Keyword.put(opts, :application_profile, :grizzly_v1)

    if Code.ensure_loaded?(api) do
      paths = Module.concat([Zwrap, Controller]).resolve_core_paths(opts)
      path = paths.core_database_path

      with false <- File.exists?(Directory.journal(path)),
           {:ok, controller} <- api.start_link(opts),
           :ok <- api.subscribe(controller),
           {:ok,
            <<4, controller_id::16, max_payload::16, home_id::binary-size(4), _operations::32>>} <-
             api.control(controller, :capabilities, []) do
        Grizzly.Events.broadcast_event(:ready, true)

        {:ok,
         %{
           api: api,
           controller: controller,
           pending: [],
           monitors: %{},
           operations: %{},
           controller_id: controller_id,
           max_payload: max_payload,
           home_id: home_id,
           path: path,
           fault: nil,
           sessions: %{},
           receiver: Process.whereis(Receiver),
           receive_pending: MapSet.new()
         }}
      else
        true -> {:stop, :directory_recovery_required}
        error -> {:stop, error}
      end
    else
      {:stop, :zwrap_dependency_not_available}
    end
  end

  @impl GenServer
  def handle_call(:ready?, _from, state),
    do: {:reply, is_nil(state.fault) and not File.exists?(Directory.journal(state.path)), state}

  def handle_call(:identity, _from, state),
    do: {:reply, Map.take(state, [:controller_id, :max_payload, :home_id]), state}

  def handle_call(:receive_snapshot, _from, state),
    do: {:reply, Map.take(state, [:api, :controller, :controller_id, :pending, :sessions]), state}

  def handle_call(:directory_options, _from, state),
    do: {:reply, [path: state.path, api: state.api, controller: &__MODULE__.controller/0], state}

  def handle_call(:home_id, _from, state) do
    case state.api.control(state.controller, :capabilities, []) do
      {:ok, <<4, id::16, max::16, home::binary-size(4), _ops::32>>} ->
        {:reply, Base.encode16(home),
         %{state | controller_id: id, max_payload: max, home_id: home}}

      _ ->
        {:reply, nil, state}
    end
  end

  def handle_call(:zniffer_network_keys, _from, state) do
    result =
      with {:ok, %{home_id: home} = keys} <- state.api.get_network_keys(state.controller),
           true <- is_binary(home) and byte_size(home) == 4 do
        Grizzly.NetworkKeys.zniffer(Base.encode16(home), Grizzly.NetworkKeys.from_native(keys))
      else
        {:error, _} = error -> error
        _ -> {:error, :identity_unavailable}
      end

    {:reply, result, state}
  end

  def handle_call(:network_keys, _from, state) do
    result =
      with {:ok, keys} <- state.api.get_network_keys(state.controller) do
        Grizzly.NetworkKeys.from_native(keys)
      end

    {:reply, result, state}
  end

  def handle_call(:controller, _from, state), do: {:reply, state.controller, state}

  def handle_call({:session, node, endpoint, commands}, {pid, _}, state) do
    case state.api.mailbox_hold(state.controller, node, 0) do
      {:ok, lease} ->
        state = monitor_client(state, pid)
        session = %{node: node, endpoint: endpoint, commands: commands, lease: lease}
        {:reply, :ok, put_in(state.sessions[pid], session)}

      error ->
        {:reply, error, state}
    end
  end

  def handle_call(:renew_session, {pid, _}, state) do
    case state.sessions[pid] do
      nil ->
        {:reply, :ok, state}

      session ->
        # The native ID is incarnation-scoped. Do not acquire a new lease
        # on behalf of a session invalidated by node removal or reset.
        case state.api.mailbox_hold(state.controller, session.node, session.lease) do
          {:ok, lease} -> {:reply, :ok, put_in(state.sessions[pid].lease, lease)}
          error -> {:reply, error, state}
        end
    end
  end

  def handle_call({:submit, node_id, command, ref, attempt, opts}, {pid, _}, state),
    do: submit_entry(pid, node_id, command, ref, attempt, opts, state)

  defp submit_entry(pid, node_id, command, ref, attempt, opts, state) do
    entry = %{
      pid: pid,
      ref: ref,
      attempt: attempt,
      node_id: node_id,
      endpoint: Keyword.get(opts, :destination, 0),
      command: command,
      deadline_at: opts[:deadline_at],
      native_token: nil,
      admitted_sequence: nil
    }

    result =
      cond do
        Deadline.expired?(opts) ->
          {:error, :deadline_expired}

        not is_nil(state.fault) ->
          {:error, :backend_fault}

        Management.local?(command) and node_id not in [:gateway, state.controller_id] ->
          {:error, :unsupported_backend_operation}

        Management.local?(command) and entry.endpoint != 0 ->
          {:error, :unsupported_backend_option}

        Management.local?(command) ->
          Management.submit(state, entry)

        node_id == :gateway and Capabilities.query_command?(command) and entry.endpoint == 0 ->
          Management.application_query(state, entry)

        node_id == :gateway ->
          {:error, :unsupported_backend_command}

        true ->
          # A logical retry gives up its old application lane. Native ownership
          # of any accepted transmission remains until its real callback.
          for previous <- state.pending,
              previous.pid == pid and previous.ref == ref,
              do: release_native(state, previous)

          send_application(state, entry)
      end

    case result do
      {:ok, state, token} ->
        register_entry(state, %{entry | native_token: token})

      {:ok, state} ->
        register_entry(state, entry)

      {:error, _} = error ->
        {:reply, error, state}
    end
  end

  defp register_entry(state, entry) do
    state = monitor_client(state, entry.pid)
    pending = Enum.reject(state.pending, &(&1.pid == entry.pid and &1.ref == entry.ref))
    {:reply, :ok, %{state | pending: pending ++ [entry]}}
  end

  @impl GenServer
  def handle_cast({:release_session, pid}, state),
    do: {:noreply, release_session_entry(state, pid)}

  def handle_cast({:release, pid, ref}, state) do
    state = release_request(state, pid, ref)
    {:noreply, state}
  end

  def handle_cast({:receive_done, ref}, state),
    do: {:noreply, %{state | receive_pending: MapSet.delete(state.receive_pending, ref)}}

  def handle_cast({:receiver_started, pid}, state),
    do: {:noreply, %{state | receiver: pid, receive_pending: MapSet.new()}}

  @impl GenServer
  def handle_info({:zwrap, :mailbox_admitted, %{context: {pid, ref, attempt}} = fields}, state) do
    pending =
      Enum.map(state.pending, fn entry ->
        if entry.pid == pid and entry.ref == ref and entry.attempt == attempt,
          do: %{entry | admitted_sequence: fields[:observed_sequence]},
          else: entry
      end)

    {:noreply, %{state | pending: pending}}
  end

  def handle_info(
        {:zwrap, :mailbox_retired, %{context: {pid, ref, attempt}, reason: reason}},
        state
      ) do
    case Enum.find(state.pending, &(&1.pid == pid and &1.ref == ref and &1.attempt == attempt)) do
      nil ->
        {:noreply, state}

      entry ->
        notify_non_tx(entry, reason)
        {:noreply, release_request(state, pid, ref)}
    end
  end

  def handle_info(
        {:zwrap, :send_data_appl_complete, %{context: {pid, ref, attempt}} = fields},
        state
      ) do
    if Enum.any?(state.pending, &(&1.pid == pid and &1.ref == ref and &1.attempt == attempt)) do
      entry =
        Enum.find(state.pending, &(&1.pid == pid and &1.ref == ref and &1.attempt == attempt))

      case fields.status do
        status when status in [:mailbox_expired, :mailbox_cancelled] ->
          notify_non_tx(entry, status)

        status ->
          kind = if status in [:ok, :verified], do: :tx_success, else: :tx_failure
          Statistics.record(entry.node_id, kind, fields[:tx_report])

          if status in [:ok, :verified] do
            send(pid, {:backend_ack, ref, attempt, fields[:tx_report]})
          else
            send(pid, {:backend_failure, ref, attempt, status})
          end
      end
    end

    {:noreply, state}
  end

  def handle_info({:zwrap, :unsolicited_frame_received, fields}, state) do
    fields = Map.put(fields, :received_at, System.monotonic_time(:millisecond))
    Grizzly.Trace.log(fields.node_id, :grizzly, fields.frame)
    Grizzly.Events.broadcast_event(:raw_frame, fields)
    Statistics.record(fields.node_id, :rx)

    state =
      if MapSet.size(state.receive_pending) < 128 and is_pid(state.receiver) and
           Process.alive?(state.receiver) do
        ref = make_ref()
        GenServer.cast(state.receiver, {:frame, self(), state.controller, ref, fields})
        %{state | receive_pending: MapSet.put(state.receive_pending, ref)}
      else
        Grizzly.Events.broadcast_event(:native_event, %{event: :receive_dropped, reason: :busy})
        state
      end

    {:noreply, state}
  end

  def handle_info({:zwrap, :tx_observation, fields}, state) do
    Statistics.record_native(fields)
    Grizzly.Events.broadcast_event(:native_event, %{event: :tx_observation, fields: fields})
    {:noreply, state}
  end

  def handle_info({:zwrap, :maintenance_fault, fields}, state) do
    Grizzly.Events.broadcast_event(:ready, false)
    {:noreply, %{state | fault: fields.reason}}
  end

  def handle_info({:zwrap, :port_exit, _reason}, state), do: {:stop, :native_port_exit, state}

  def handle_info({:zwrap, event, fields}, state) do
    Grizzly.Events.broadcast_event(:native_event, %{event: event, fields: fields})
    {:noreply, Management.handle_event(state, event, fields)}
  end

  def handle_info({:DOWN, monitor, :process, pid, _reason} = message, state) do
    if state.monitors[pid] == monitor do
      refs = state.pending |> Enum.filter(&(&1.pid == pid)) |> Enum.map(& &1.ref)
      state = Enum.reduce(refs, state, &release_request(&2, pid, &1))
      state = release_session_entry(state, pid)

      {:noreply,
       %{
         state
         | monitors: Map.delete(state.monitors, pid),
           sessions: Map.delete(state.sessions, pid)
       }}
    else
      {:noreply, Inventory.handle_message(message, state)}
    end
  end

  def handle_info(message, state), do: {:noreply, Inventory.handle_message(message, state)}

  @impl GenServer
  def terminate(_reason, state) do
    if Process.alive?(state.controller), do: GenServer.stop(state.controller)
  end

  defp send_application(state, entry) do
    payload = ZWave.to_binary(entry.command)
    endpoint = entry.endpoint

    cond do
      not is_integer(endpoint) or endpoint not in 0..127 ->
        {:error, :unsupported_backend_option}

      not (entry.node_id in 1..232 or entry.node_id in 256..4000) ->
        {:error, :invalid_node_id}

      byte_size(payload) + if(endpoint == 0, do: 0, else: 4) > state.max_payload ->
        {:error, :payload_too_large}

      true ->
        payload =
          if endpoint == 0, do: payload, else: <<0x60, 0x0D, 0, endpoint, payload::binary>>

        Grizzly.Trace.log(:grizzly, entry.node_id, payload)

        case admission(entry) do
          :ok -> send_native(state, entry, payload)
          error -> error
        end
    end
  rescue
    _error in [ArgumentError, FunctionClauseError, MatchError, KeyError] ->
      {:error, :invalid_backend_argument}
  end

  defp admission(entry) do
    if System.monotonic_time(:millisecond) >= entry.deadline_at,
      do: {:error, :deadline_expired},
      else: :ok
  end

  defp send_native(state, entry, payload) do
    case state.api.mailbox_submit(
           state.controller,
           entry.node_id,
           payload,
           {entry.pid, entry.ref, entry.attempt},
           entry.deadline_at
         ) do
      {:ok, token} -> {:ok, state, token}
      error -> error
    end
  end

  defp notify_non_tx(entry, :mailbox_expired),
    do: send(entry.pid, {:backend_failure, entry.ref, entry.attempt, :mailbox_expired})

  defp notify_non_tx(entry, :mailbox_cancelled),
    do: send(entry.pid, {:backend_failure, entry.ref, entry.attempt, :mailbox_cancelled})

  defp release_native(_state, %{native_token: nil}), do: :ok

  defp release_native(state, entry) do
    # Losing the ownership channel must retire the helper, not orphan a lane.
    :ok = state.api.mailbox_release(state.controller, entry.native_token)
  end

  defp release_session_entry(state, pid) do
    case Map.pop(state.sessions, pid) do
      {nil, _} ->
        state

      {session, sessions} ->
        :ok = state.api.mailbox_release_lease(state.controller, session.lease)
        %{state | sessions: sessions}
    end
  end

  defp monitor_client(state, pid) do
    if Map.has_key?(state.monitors, pid),
      do: state,
      else: put_in(state.monitors[pid], Process.monitor(pid))
  end

  defp release_request(state, pid, ref) do
    {removed, pending} = Enum.split_with(state.pending, &(&1.pid == pid and &1.ref == ref))
    Enum.each(removed, &release_native(state, &1))

    # Keep context-free native operations reserved after caller timeout/death.
    # Only their actual callback may free the slot; otherwise a late callback
    # could complete a newer request of the same type.
    state = %{state | pending: pending}

    if Enum.any?(pending, &(&1.pid == pid)) or Map.has_key?(state.sessions, pid) do
      state
    else
      case Map.pop(state.monitors, pid) do
        {nil, _} ->
          state

        {monitor, monitors} ->
          Process.demonitor(monitor, [:flush])
          %{state | monitors: monitors}
      end
    end
  end
end
