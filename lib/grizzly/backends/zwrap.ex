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
  alias Grizzly.Backends.Zwrap.Journal
  alias Grizzly.Backends.Zwrap.Management
  alias Grizzly.Backends.Zwrap.Receiver
  alias Grizzly.Backends.Zwrap.Recovery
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

  @doc false
  def epoch(), do: :persistent_term.get({__MODULE__, :epoch}, nil)

  @doc "Actual controller identity and negotiated payload capacity."
  def identity(), do: GenServer.call(__MODULE__, :identity)

  @doc false
  def recovery_context(), do: GenServer.call(__MODULE__, :recovery_context)

  @doc "Current native operation reservation and most recent observed outcome."
  def management_status(), do: GenServer.call(__MODULE__, :management_status)

  @doc "Stop the native helper at a quiet boundary; busy leaves it running."
  def stop_native(), do: GenServer.call(__MODULE__, :stop_native, 45_000)

  @doc "Start a new helper after confirmed planned stop, with the same identity."
  def start_native(), do: GenServer.call(__MODULE__, :start_native, 60_000)

  @doc "Restart a quiet native helper; does not reset the network."
  def restart_native() do
    with :ok <- stop_native(), do: start_native()
  end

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
    Process.flag(:trap_exit, true)
    {api, opts} = Keyword.pop(options.zwrap_options, :api, Zwrap)

    if Keyword.get(opts, :mailbox_options, []) != [] do
      raise ArgumentError,
            "mailbox_options are no longer supported; the native core owns mailbox policy"
    end

    opts = Keyword.drop(opts, [:mailbox_options, :recover_read_only, :recover_inclusion])
    opts = Keyword.put_new(opts, :serial_port, options.serial_port)
    opts = initialization_options(options, opts)
    opts = Keyword.put(opts, :application_profile, :grizzly_v1)

    if Code.ensure_loaded?(api) do
      paths = Module.concat([Zwrap, Controller]).resolve_core_paths(opts)
      path = paths.core_database_path
      Recovery.record_startup(path, :starting)

      with {:ok, recovery} <- Directory.startup_recovery(path),
           {:ok, controller} <- api.start_link(recovery_options(opts, recovery)),
           :ok <- api.subscribe(controller),
           {:ok,
            <<5, controller_id::16, max_payload::16, home_id::binary-size(4), _operations::32>>} <-
             api.control(controller, :capabilities, []),
           true <-
             (controller_id in 1..232 or controller_id in 256..4000) and max_payload > 0 and
               home_id != <<0::32>>,
           {:ok, <<role, suc::16>>} <- api.control(controller, :controller_role, []),
           :ok <- Directory.complete_startup_recovery(path, recovery) do
        case recovery do
          {:read, _} ->
            Logger.info("Recovered interrupted read-only native directory maintenance")

          {:inclusion, _} ->
            Logger.info("Reconciled pending inclusion against existing controller membership")

          :normal ->
            :ok
        end

        Recovery.record_startup(path, :ready)
        Grizzly.Events.broadcast_event(:ready, true)
        epoch = make_ref()
        :persistent_term.put({__MODULE__, :epoch}, epoch)

        {:ok,
         %{
           api: api,
           opts: opts,
           controller: controller,
           epoch: epoch,
           native_operation: nil,
           last_management: nil,
           pending: [],
           monitors: %{},
           operations: %{},
           controller_id: controller_id,
           max_payload: max_payload,
           home_id: home_id,
           role: %{controller_capabilities: role, suc_node_id: suc},
           path: path,
           fault: nil,
           sessions: %{},
           receiver: Process.whereis(Receiver),
           receive_pending: MapSet.new()
         }}
      else
        false ->
          Recovery.record_startup(path, {:error, :identity_unavailable})
          {:stop, :identity_unavailable}

        {:error, _} = error ->
          Recovery.record_startup(path, error)
          {:stop, error}

        _ ->
          Recovery.record_startup(path, {:error, :unexpected_startup_reply})
          {:stop, :unexpected_startup_reply}
      end
    else
      {:stop, :zwrap_dependency_not_available}
    end
  end

  # Recovery intent is derived from the durable journal, not a persistent
  # runtime option. Do not retain it in the ordinary planned-restart options.
  defp recovery_options(opts, :normal), do: Keyword.delete(opts, :recover_read_only)

  defp recovery_options(opts, {:read, _}), do: Keyword.put(opts, :recover_read_only, true)

  defp recovery_options(opts, {:inclusion, _}), do: Keyword.put(opts, :recover_inclusion, true)

  @impl GenServer
  def handle_call(:ready?, _from, state),
    do: {:reply, available?(state) and not Map.has_key?(state.operations, :reset), state}

  def handle_call(:recovery_context, _from, state) do
    result =
      if available?(state) and state.operations == %{} and is_nil(state.native_operation) do
        {:ok, %{controller_id: state.controller_id, token: {state.epoch, state.last_management}}}
      else
        {:error, :controller_unavailable}
      end

    {:reply, result, state}
  end

  def handle_call(:management_status, _from, state) do
    {:reply,
     %{
       active: state.native_operation,
       last: state.last_management,
       fault: state.fault,
       epoch: state.epoch
     }, state}
  end

  def handle_call(:stop_native, _from, %{controller: nil, fault: nil} = state),
    do: {:reply, :ok, state}

  def handle_call(:stop_native, _from, state) do
    if available?(state) and state.operations == %{} and is_nil(state.native_operation) and
         state.pending == [] and state.sessions == %{} and MapSet.size(state.receive_pending) == 0 do
      shutdown_at_boundary(state)
    else
      {:reply, {:error, :busy}, state}
    end
  end

  def handle_call(:start_native, _from, %{controller: nil, fault: nil} = state) do
    if File.exists?(Directory.journal(state.path)) or File.exists?(transition_journal(state.path)) do
      {:reply, {:error, :recovery_required}, state}
    else
      case state.api.start_link(state.opts) do
        {:ok, controller} ->
          state = %{state | controller: controller}

          with :ok <- state.api.subscribe(controller),
               {:ok, identity} <- read_identity(state),
               true <-
                 identity.home_id == state.home_id and
                   identity.controller_id == state.controller_id and identity.role == state.role do
            :ok = Directory.resume()
            Grizzly.Events.broadcast_event(:ready, true)
            {:reply, :ok, Map.merge(state, identity)}
          else
            _ ->
              {:reply, {:error, :identity_recovery_required},
               fault(state, :identity_recovery_required)}
          end

        error ->
          {:reply, error, state}
      end
    end
  end

  def handle_call(:start_native, _from, state), do: {:reply, {:error, :busy}, state}

  def handle_call(:identity, _from, state),
    do: {:reply, Map.take(state, [:controller_id, :max_payload, :home_id, :epoch, :role]), state}

  def handle_call(:receive_snapshot, _from, state),
    do:
      {:reply,
       Map.take(state, [:api, :controller, :controller_id, :pending, :sessions, :epoch])
       |> Map.put(:available?, available?(state) and not Map.has_key?(state.operations, :reset)),
       state}

  def handle_call(:directory_options, _from, state),
    do: {:reply, [path: state.path, api: state.api, controller: &__MODULE__.controller/0], state}

  def handle_call(:home_id, _from, state) do
    if available?(state) and not Map.has_key?(state.operations, :reset),
      do: {:reply, Base.encode16(state.home_id), state},
      else: {:reply, nil, state}
  end

  def handle_call(operation, _from, %{controller: nil} = state)
      when operation in [:network_keys, :zniffer_network_keys],
      do: {:reply, {:error, :backend_down}, state}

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
    if not available?(state) or Map.has_key?(state.operations, :reset) do
      {:reply, {:error, :backend_down}, state}
    else
      hold_session(state, node, endpoint, commands, pid)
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

  defp hold_session(state, node, endpoint, commands, pid) do
    case state.api.mailbox_hold(state.controller, node, 0) do
      {:ok, lease} ->
        state = monitor_client(state, pid)
        session = %{node: node, endpoint: endpoint, commands: commands, lease: lease}
        {:reply, :ok, put_in(state.sessions[pid], session)}

      error ->
        {:reply, error, state}
    end
  end

  defp submit_entry(pid, node_id, command, ref, attempt, opts, state) do
    entry = %{
      pid: pid,
      ref: ref,
      attempt: attempt,
      node_id: node_id,
      endpoint: Keyword.get(opts, :destination, 0),
      command: command,
      deadline_at: opts[:deadline_at],
      management_client: opts[:management_client],
      native_token: nil,
      admitted_sequence: nil
    }

    result =
      cond do
        Deadline.expired?(opts) ->
          {:error, :deadline_expired}

        not is_pid(state.controller) or not Process.alive?(state.controller) ->
          {:error, :backend_down}

        not is_nil(state.fault) ->
          {:error, :backend_fault}

        File.exists?(Directory.journal(state.path)) ->
          {:error, :busy}

        state.operations == %{} and File.exists?(transition_journal(state.path)) ->
          {:error, :recovery_required}

        opts[:backend_epoch] != nil and opts[:backend_epoch] != state.epoch ->
          {:error, :identity_changed}

        Map.has_key?(state.operations, :reset) ->
          {:error, :busy}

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
  def handle_info({:zwrap, _, %{helper_pid: helper}}, state) when helper != state.controller,
    do: {:noreply, state}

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
    fields =
      fields
      |> Map.put(:received_at, System.monotonic_time(:millisecond))
      |> Map.put(:epoch, state.epoch)

    Grizzly.Trace.log(fields.node_id, :grizzly, fields.frame)
    Grizzly.Events.broadcast_event(:raw_frame, fields)
    Statistics.record(fields.node_id, :rx)

    state =
      if available?(state) and not Map.has_key?(state.operations, :reset) and
           MapSet.size(state.receive_pending) < 128 and is_pid(state.receiver) and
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

  def handle_info({:EXIT, controller, reason}, %{controller: controller} = state) do
    if File.exists?(transition_journal(state.path)) or not is_nil(state.native_operation) do
      state = fault(state, :management_recovery_required)

      if Process.whereis(Grizzly.InclusionServer),
        do: send(Grizzly.InclusionServer, {:grizzly, :error, :backend_down})

      # The old helper has been lost, not confirmed successful. Do not replay
      # or automatically reopen the radio across an uncertain operation.
      {:noreply, invalidate_epoch(%{state | controller: nil, pending: [], sessions: %{}})}
    else
      Grizzly.Events.broadcast_event(:ready, false)
      {:stop, {:native_controller_exit, reason}, state}
    end
  end

  def handle_info({:EXIT, _, _}, state), do: {:noreply, state}
  # Linked controller exit is authoritative; an untagged old port notification
  # cannot retire a newly started helper.
  def handle_info({:zwrap, :port_exit, _reason}, state), do: {:noreply, state}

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
    if is_pid(state.controller) and Process.alive?(state.controller),
      do: GenServer.stop(state.controller)
  end

  defp shutdown_at_boundary(state) do
    with :ok <- create_transition_journal(state, :shutdown) do
      case state.api.shutdown(state.controller) do
        :ok ->
          finish_shutdown(%{state | controller: nil}, :ok)

        {:error, reason} = error when reason in [:busy, :maintenance_active] ->
          finish_shutdown(state, error)

        error ->
          {:reply, error, fault(state, :shutdown_unconfirmed)}
      end
    else
      error -> {:reply, error, state}
    end
  end

  defp finish_shutdown(state, result) do
    case Journal.remove(transition_journal(state.path)) do
      :ok when result == :ok ->
        Grizzly.Events.broadcast_event(:ready, false)
        {:reply, :ok, invalidate_epoch(state)}

      :ok ->
        Directory.resume()
        {:reply, result, state}

      _ ->
        {:reply, {:error, :transition_journal_fault}, fault(state, :transition_journal_fault)}
    end
  end

  defp available?(state) do
    is_pid(state.controller) and Process.alive?(state.controller) and is_nil(state.fault) and
      not File.exists?(Directory.journal(state.path)) and
      (state.operations != %{} or not File.exists?(transition_journal(state.path)))
  end

  defp transition_journal(path), do: path <> ".host-transition"

  @doc false
  @journaled [:reset, :inclusion, :exclusion, :failed_remove]
  def prepare_management(state, key) when key in @journaled do
    # A prior transition outcome must be reconciled before any new reset.
    if key == :reset and
         (Enum.any?(state.pending, &(&1.native_token != nil)) or state.sessions != %{} or
            MapSet.size(state.receive_pending) != 0) do
      {:error, :busy}
    else
      create_transition_journal(state, key)
    end
  end

  def prepare_management(_state, _key), do: :ok

  defp create_transition_journal(state, key) do
    # Directory owns admission, including workers which have not created their
    # marker yet. A filename check alone races with that reservation.
    with :ok <- Directory.pause() do
      path = transition_journal(state.path)

      case Journal.create(path, "v1 #{key} pending\n") do
        :ok ->
          Logger.info("Native management transition recorded: #{key}")
          :ok

        {:error, :eexist} ->
          {:error, :recovery_required}

        error ->
          if Journal.absent?(path), do: Directory.resume()
          error
      end
    end
  end

  @doc false
  def management_rejected(state, key) when key in @journaled do
    with :ok <- Journal.remove(transition_journal(state.path)) do
      Logger.info("Native management transition rejected before submission: #{key}")
      Directory.resume()
    end
  end

  def management_rejected(_state, _key), do: :ok

  @doc false
  def complete_reset(state, %{result: :success, home_id: home}) do
    with {:ok, %{home_id: ^home} = identity} <- read_identity(state),
         :ok <- Grizzly.Storage.delete_all(),
         :ok <- Grizzly.Associations.delete_all() do
      {:ok, state |> Map.merge(identity) |> invalidate_epoch(state.operations[:reset].pid)}
    else
      _ -> {:error, fault(state, :identity_recovery_required)}
    end
  rescue
    _ -> {:error, fault(state, :identity_recovery_required)}
  catch
    :exit, _ -> {:error, fault(state, :identity_recovery_required)}
  end

  def complete_reset(state, %{result: :error}) do
    with {:ok, identity} <- read_identity(state),
         true <-
           identity.home_id == state.home_id and identity.controller_id == state.controller_id do
      {:ok, state}
    else
      _ -> {:error, fault(state, :identity_recovery_required)}
    end
  end

  def complete_reset(state, _), do: {:error, fault(state, :identity_recovery_required)}

  @doc false
  def management_retired(state, key) when key in @journaled do
    if is_nil(state.fault) do
      with :ok <- retire_member_facts(state, key),
           :ok <- Journal.remove(transition_journal(state.path)) do
        Logger.info("Native management transition retired: #{key}")
        :ok = Directory.resume()
        state
      else
        _ -> fault(state, :transition_journal_fault)
      end
    else
      state
    end
  end

  def management_retired(state, _key), do: state

  # Only a genuine successful removal, at retirement, retires host metadata.
  # A foreign exclusion has no local node ID. Keep the durable transition
  # marker if storage reconciliation cannot complete.
  defp retire_member_facts(state, key) when key in [:exclusion, :failed_remove] do
    case state.operations[key][:terminal] do
      {:report, %{params: params}} ->
        node = params[:node_id]

        cond do
          params[:status] != :done ->
            :ok

          node == 0 and key == :exclusion ->
            :ok

          key == :failed_remove and node != state.operations[key].command.params[:node_id] ->
            {:error, :invalid_removed_member}

          node != state.controller_id and (node in 1..232 or node in 256..4000) ->
            Grizzly.Storage.delete_matches(["node", Integer.to_string(node)])

          true ->
            {:error, :invalid_removed_member}
        end

      _ ->
        :ok
    end
  rescue
    _ -> {:error, :storage_reconciliation_failed}
  catch
    :exit, _ -> {:error, :storage_reconciliation_failed}
  end

  defp retire_member_facts(_state, _key), do: :ok

  defp read_identity(state) do
    case state.api.control(state.controller, :capabilities, []) do
      {:ok, <<5, id::16, max::16, home::binary-size(4), _::32>>}
      when (id in 1..232 or id in 256..4000) and max > 0 and home != <<0::32>> ->
        case state.api.control(state.controller, :controller_role, []) do
          {:ok, <<role, suc::16>>} ->
            {:ok,
             %{
               controller_id: id,
               home_id: home,
               max_payload: max,
               role: %{controller_capabilities: role, suc_node_id: suc}
             }}

          _ ->
            {:error, :identity_unavailable}
        end

      _ ->
        {:error, :identity_unavailable}
    end
  end

  defp fault(state, reason) do
    Grizzly.Events.broadcast_event(:ready, false)
    %{state | fault: reason}
  end

  defp invalidate_epoch(state, keep \\ nil) do
    epoch = make_ref()
    :persistent_term.put({__MODULE__, :epoch}, epoch)

    for {pid, _} <-
          Registry.select(Grizzly.ConnectionRegistry, [{{:_, :"$1", :_}, [], [{{:"$1", true}}]}]) do
      send(pid, {:backend_epoch_changed, epoch, pid == keep})
    end

    %{state | epoch: epoch}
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
