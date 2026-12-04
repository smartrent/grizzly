defmodule Grizzly.Backends.Zwrap.Directory do
  @moduledoc """
  Direct SQLite access, serialized behind an exclusive native maintenance lease.

  Edits never mean RF exclusion. Interrupted writes and ambiguous maintenance
  journals prevent automatic startup. A known interrupted read can be recovered
  by a new helper only after validated, non-destructive persistent initialization.
  """
  use GenServer

  alias Exqlite.Sqlite3
  alias Grizzly.Backends.Zwrap.Journal
  alias Grizzly.Directory.Database

  require Logger

  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, if(name, do: [name: name], else: []))
  end

  def journal(path), do: path <> ".host-maintenance"

  # Exact legacy markers only. An inclusion marker additionally requires the
  # helper's strict, pre-initialization settled-membership reconciliation.
  @read_journals ["v1 acquiring read\n", "v1 acquiring read\nread-or-rollback\n"]
  @inclusion_journal "v1 inclusion pending\n"

  @doc false
  def startup_recovery(path) do
    transition = path <> ".host-transition"

    case File.lstat(transition) do
      {:error, :enoent} ->
        read_journal(journal(path))

      {:ok, %{type: :regular, size: size}} when size == byte_size(@inclusion_journal) ->
        with {:ok, @inclusion_journal} <- File.read(transition),
             {:ok, read} <- read_journal(journal(path)) do
          {:ok, {:inclusion, read}}
        else
          _ -> blocked_transition()
        end

      _ ->
        blocked_transition()
    end
  end

  defp blocked_transition() do
    Logger.error("Native startup blocked by unresolved management transition journal")
    {:error, :directory_recovery_required}
  end

  defp read_journal(path) do
    case File.lstat(path) do
      {:error, :enoent} ->
        {:ok, :normal}

      {:ok, %{type: :regular, size: size}} when size <= 64 ->
        case File.read(path) do
          {:ok, bytes} when bytes in @read_journals -> {:ok, {:read, bytes}}
          _ -> {:error, :directory_recovery_required}
        end

      _ ->
        {:error, :directory_recovery_required}
    end
  end

  @doc false
  def complete_startup_recovery(path, :normal) do
    case startup_recovery(path) do
      {:ok, :normal} -> :ok
      _ -> {:error, :directory_recovery_required}
    end
  end

  def complete_startup_recovery(path, {:read, bytes}) when bytes in @read_journals do
    # The caller has initialized a new exclusive persistence owner in strict
    # recovery mode and verified its identity. Never release a changed marker.
    with {:ok, {:read, ^bytes}} <- startup_recovery(path),
         :ok <- Journal.remove(journal(path)) do
      :ok
    else
      _ -> {:error, :directory_recovery_required}
    end
  end

  def complete_startup_recovery(path, {:inclusion, read} = recovery) do
    # The strict native initialization has reconciled actual membership, not
    # reconstructed the old terminal result. Retire the read marker first so
    # an interruption leaves another verifiable inclusion recovery.
    with {:ok, ^recovery} <- startup_recovery(path),
         :ok <- retire_read(path, read),
         {:ok, {:inclusion, :normal}} <- startup_recovery(path),
         :ok <- Journal.remove(path <> ".host-transition") do
      :ok
    else
      _ -> {:error, :directory_recovery_required}
    end
  end

  defp retire_read(_path, :normal), do: :ok

  defp retire_read(path, {:read, bytes}) when bytes in @read_journals,
    do: Journal.remove(journal(path))

  @doc false
  def pause(server \\ __MODULE__), do: GenServer.call(server, :pause)
  @doc false
  def resume(server \\ __MODULE__), do: GenServer.call(server, :resume)

  @doc "Read a coherent network/node/endpoint snapshot, including incomplete rows."
  def snapshot(server \\ __MODULE__) do
    transaction(server, :read, &read_snapshot/1)
  end

  @doc false
  # The backend must keep processing native notifications while the directory
  # owns a lease. Pin the request to this helper, not a future replacement.
  def request_snapshot(controller, selection, server \\ __MODULE__) do
    fun = fn db -> read_snapshot(db, selection) end
    :gen_server.send_request(server, {:transaction, :read, fun, controller})
  end

  defp read_snapshot(db, selection \\ :all) do
    with {:ok, network} <- Database.select_one(db, "SELECT * FROM network"),
         {:ok, nodes, endpoints} <- rows(db, selection) do
      {:ok, %{network: network, nodes: nodes, endpoints: endpoints}}
    end
  end

  defp rows(db, :all) do
    with {:ok, nodes} <- Database.all_nodes(db),
         {:ok, endpoints} <- Database.select_all(db, "SELECT * FROM endpoints") do
      {:ok, nodes, endpoints}
    end
  end

  defp rows(db, :nodes) do
    with {:ok, nodes} <- Database.all_nodes(db), do: {:ok, nodes, []}
  end

  defp rows(db, {:node, id}) do
    with {:ok, node} <- Database.get_node(db, id),
         {:ok, endpoints} <- Database.get_node_endpoints(db, id) do
      {:ok, List.wrap(node), endpoints}
    end
  end

  def get_node(node_id, server \\ __MODULE__) do
    transaction(server, :read, &Database.get_node(&1, node_id))
  end

  @doc "Edit persisted node metadata; synchronize the native cache before return."
  def edit_node(node_id, attrs, server \\ __MODULE__) when is_map(attrs) do
    fields = %{
      wake_up_interval: {"wakeUp_interval", 0xFFFFFFFF},
      manufacturer_id: {"manufacturerID", 65535},
      product_type: {"productType", 65535},
      product_id: {"productID", 65535},
      state: {"state", 15},
      probe_flags: {"probe_flags", 3}
    }

    with :ok <- validate_id(node_id), {:ok, changes} <- changes(attrs, fields) do
      transaction(server, :write, fn db ->
        update(db, "nodes", changes, "nodeid = ?", [node_id])
      end)
    end
  end

  @doc "Remove cached records only, without excluding a radio device."
  def remove_cache(node_id, server \\ __MODULE__) do
    with :ok <- validate_id(node_id) do
      transaction(server, :write, fn db ->
        with {:ok, network} <- Database.select_one(db, "SELECT nodeid FROM network"),
             false <- network["nodeid"] == node_id,
             :ok <- Database.execute(db, "DELETE FROM endpoints WHERE nodeid = ?", [node_id]),
             :ok <- Database.execute(db, "DELETE FROM nodes WHERE nodeid = ?", [node_id]) do
          :ok
        else
          true -> {:error, :controller_record_protected}
          error -> error
        end
      end)
    end
  end

  @doc false
  def transaction(server, mode, fun) when mode in [:read, :write] and is_function(fun, 1),
    do: GenServer.call(server, {:transaction, mode, fun}, :infinity)

  @impl GenServer
  def init(opts) do
    Process.flag(:trap_exit, true)

    {:ok,
     %{
       path: Keyword.fetch!(opts, :path),
       api: Keyword.get(opts, :api, Zwrap),
       controller: Keyword.fetch!(opts, :controller),
       timeout: Keyword.get(opts, :timeout, 30_000),
       active: nil,
       paused: false
     }}
  end

  @impl GenServer
  def handle_call(:pause, _from, %{active: nil, paused: false} = state) do
    if Journal.absent?(journal(state.path)) do
      {:reply, :ok, %{state | paused: true}}
    else
      {:reply, {:error, :recovery_required}, state}
    end
  end

  def handle_call(:pause, _from, state), do: {:reply, {:error, :busy}, state}
  def handle_call(:resume, _from, state), do: {:reply, :ok, %{state | paused: false}}

  def handle_call({:transaction, _, _}, _from, %{paused: true} = state),
    do: {:reply, {:error, :busy}, state}

  def handle_call({:transaction, _, _, _}, _from, %{paused: true} = state),
    do: {:reply, {:error, :busy}, state}

  def handle_call({:transaction, mode, fun}, from, state),
    do: handle_call({:transaction, mode, fun, :current}, from, state)

  def handle_call({:transaction, mode, fun, expected}, from, %{active: nil} = state) do
    cond do
      not Journal.absent?(journal(state.path)) ->
        {:reply, {:error, :recovery_required}, state}

      not Journal.absent?(state.path <> ".host-transition") ->
        {:reply, {:error, :busy}, state}

      true ->
        parent = self()
        ref = make_ref()

        {pid, worker_monitor} =
          :erlang.spawn_opt(
            fn ->
              send(parent, {:transaction_result, ref, run(state, mode, fun, expected)})
            end,
            [:link, :monitor]
          )

        owner_monitor = Process.monitor(elem(from, 0))
        timer = Process.send_after(self(), {:transaction_timeout, ref}, state.timeout)

        active = %{
          ref: ref,
          mode: mode,
          pid: pid,
          from: from,
          worker_monitor: worker_monitor,
          owner_monitor: owner_monitor,
          timer: timer,
          cancelled: false
        }

        {:noreply, %{state | active: active}}
    end
  end

  def handle_call({:transaction, _, _, _}, _from, state), do: {:reply, {:error, :busy}, state}

  @impl GenServer
  def handle_info(
        {:transaction_result, ref, result},
        %{active: %{ref: ref, cancelled: false} = active} = state
      ) do
    GenServer.reply(active.from, result)
    {:noreply, finish(state)}
  end

  def handle_info({:transaction_timeout, ref}, %{active: %{ref: ref}} = state),
    do: {:noreply, cancel_worker(state, :maintenance_timeout)}

  def handle_info(
        {:DOWN, monitor, :process, _pid, _reason},
        %{active: %{worker_monitor: monitor} = active} = state
      ) do
    unless active.cancelled, do: GenServer.reply(active.from, {:error, :maintenance_owner_down})
    {:noreply, finish(state)}
  end

  def handle_info(
        {:DOWN, monitor, :process, _pid, _reason},
        %{active: %{owner_monitor: monitor}} = state
      ),
      do: {:noreply, cancel_worker(state, :maintenance_owner_down)}

  def handle_info(_, state), do: {:noreply, state}

  @impl GenServer
  def terminate(_, %{active: nil}), do: :ok
  def terminate(_, %{active: active}), do: Process.exit(active.pid, :kill)

  # A cancellation signal is not definitive worker retirement. In particular,
  # don't admit a management transition while that worker could still create
  # its maintenance marker or request a lease.
  defp cancel_worker(%{active: %{cancelled: true}} = state, _reason), do: state

  defp cancel_worker(%{active: active} = state, reason) do
    Process.exit(active.pid, :kill)
    GenServer.reply(active.from, {:error, reason})
    put_in(state.active.cancelled, true)
  end

  defp finish(%{active: active} = state) do
    Process.cancel_timer(active.timer)
    Process.demonitor(active.owner_monitor, [:flush])
    Process.demonitor(active.worker_monitor, [:flush])
    %{state | active: nil}
  end

  defp run(state, mode, fun, expected) do
    controller =
      if is_function(state.controller, 0), do: state.controller.(), else: state.controller

    # A pinned observation must use the configured owner, not an arbitrary
    # helper supplied by the caller or a replacement after backend restart.
    cond do
      is_nil(controller) ->
        {:error, :backend_down}

      expected == :current or expected == controller ->
        run_with_journal(state, controller, mode, fun)

      true ->
        {:error, :controller_changed}
    end
  end

  defp run_with_journal(state, controller, mode, fun) do
    path = journal(state.path)

    with {:ok, io} <- Journal.open(path, "v1 acquiring #{mode}\n") do
      try do
        case state.api.maintenance_acquire(controller) do
          {:ok, token} ->
            sql_window(state, controller, token, mode, fun, io)

          {:error, reason} = error when reason in [:busy, :maintenance_active] ->
            with :ok <- Journal.remove(path), do: error

          error ->
            error
        end
      after
        File.close(io)
      end
    else
      {:error, :eexist} -> {:error, :recovery_required}
      error -> error
    end
  end

  defp sql_window(state, controller, token, mode, fun, journal_io) do
    result =
      if File.exists?(state.path) do
        # SQLite's open flags enforce read-only access even if a callback
        # attempts to change query_only. Neither mode may create a missing DB.
        sqlite_mode = if mode == :read, do: :readonly, else: :readwrite

        with {:ok, db} <- Sqlite3.open(state.path, mode: sqlite_mode) do
          try do
            transact(db, mode, fun)
          after
            Sqlite3.close(db)
          end
        end
      else
        {:error, :database_missing}
      end

    committed? = mode == :write and match?({:ok, _}, result)
    :ok = IO.binwrite(journal_io, if(committed?, do: "committed\n", else: "read-or-rollback\n"))
    :ok = :file.sync(journal_io)

    case state.api.maintenance_release(controller, token, committed?) do
      :ok ->
        with :ok <- Journal.remove(journal(state.path)), do: result

      error ->
        {:error, {:synchronization_failed, error}}
    end
  end

  defp transact(db, mode, fun) do
    begin_sql = if mode == :write, do: "BEGIN IMMEDIATE", else: "PRAGMA query_only=ON; BEGIN"

    with :ok <- Sqlite3.execute(db, "PRAGMA busy_timeout=250"),
         :ok <- Sqlite3.execute(db, begin_sql) do
      try do
        with {:ok, %{"version_major" => 1, "version_minor" => 0}} <-
               Database.select_one(db, "SELECT * FROM network"),
             {:ok, value} <- normalize(fun.(db)),
             :ok <- Sqlite3.execute(db, "COMMIT") do
          {:ok, value}
        else
          {:ok, _} -> {:error, :unsupported_schema}
          error -> error
        end
      rescue
        _ -> {:error, :transaction_failed}
      after
        # Harmless after COMMIT; essential for every error path.
        Sqlite3.execute(db, "ROLLBACK")
      end
    end
  end

  defp normalize(:ok), do: {:ok, :ok}
  defp normalize({:ok, _} = result), do: result
  defp normalize({:error, _} = error), do: error
  defp normalize(_), do: {:error, :invalid_transaction_result}

  defp update(db, table, changes, where, bindings) do
    setters = Enum.map_join(changes, ", ", fn {key, _} -> key <> " = ?" end)
    values = Enum.map(changes, &elem(&1, 1))
    Database.execute(db, "UPDATE #{table} SET #{setters} WHERE #{where}", values ++ bindings)
  end

  defp changes(attrs, fields) when map_size(attrs) > 0 do
    Enum.reduce_while(attrs, {:ok, []}, fn {key, value}, {:ok, acc} ->
      case fields[key] do
        {column, max} when is_integer(value) and value >= 0 and value <= max ->
          {:cont, {:ok, [{column, value} | acc]}}

        _ ->
          {:halt, {:error, :invalid_metadata}}
      end
    end)
  end

  defp changes(_, _), do: {:error, :invalid_metadata}

  defp validate_id(id) when id in 1..232 or id in 256..4000, do: :ok
  defp validate_id(_), do: {:error, :invalid_node_id}
end
