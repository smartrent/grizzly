defmodule Grizzly.NativeDirectoryTest do
  use ExUnit.Case, async: true

  alias Exqlite.Sqlite3
  alias Grizzly.Backends.Zwrap.Directory
  alias Grizzly.Backends.Zwrap.Journal
  alias Grizzly.Backends.Zwrap.Recovery
  alias Grizzly.Directory.Database

  defmodule Lease do
    def maintenance_acquire(owner) do
      send(owner, {:acquired, self()})
      {:ok, 42}
    end

    def maintenance_release(owner, token, reload) do
      send(owner, {:released, token, reload})
      :ok
    end
  end

  setup do
    nonce = Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)
    path = Path.join(System.tmp_dir!(), "grizzly-directory-#{nonce}.db")
    {:ok, db} = Sqlite3.open(path)

    :ok =
      Sqlite3.execute(db, """
      CREATE TABLE network(homeid INTEGER, nodeid INTEGER, version_major INTEGER, version_minor INTEGER);
      INSERT INTO network VALUES(123,7,1,0);
      CREATE TABLE nodes(nodeid INTEGER PRIMARY KEY, wakeUp_interval INTEGER, state INTEGER);
      INSERT INTO nodes VALUES(7,0,13),(256,120,13);
      CREATE TABLE endpoints(nodeid INTEGER,endpointid INTEGER);
      INSERT INTO endpoints VALUES(256,0),(256,1);
      """)

    Sqlite3.close(db)
    {:ok, directory} = Directory.start_link(name: nil, path: path, api: Lease, controller: self())
    Process.unlink(directory)

    on_exit(fn ->
      if Process.alive?(directory), do: GenServer.stop(directory)
      File.rm(path)
      File.rm(Directory.journal(path))
    end)

    %{path: path, directory: directory}
  end

  test "multi-row changes commit and reload; controller protection uses actual ID", %{
    directory: directory,
    path: path
  } do
    assert {:ok, :ok} = Directory.edit_node(256, %{wake_up_interval: 600}, directory)
    assert_receive {:acquired, _}
    assert_receive {:released, 42, true}
    refute File.exists?(Directory.journal(path))

    assert {:ok, %{"wakeUp_interval" => 600}} =
             Directory.transaction(
               directory,
               :read,
               &Database.select_one(&1, "SELECT wakeUp_interval FROM nodes WHERE nodeid=256")
             )

    assert_receive {:released, 42, false}
    assert {:error, :controller_record_protected} = Directory.remove_cache(7, directory)
    assert {:ok, :ok} = Directory.remove_cache(256, directory)

    assert {:ok, []} =
             Directory.transaction(
               directory,
               :read,
               &Database.select_all(&1, "SELECT * FROM endpoints WHERE nodeid=256")
             )
  end

  test "console status is safe with no backend startup", %{path: path} do
    dir = path <> "-status"
    File.mkdir!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    db = Path.join(dir, "resource_directory.db")
    File.write!(db <> ".host-transition", "v1 inclusion pending\n")
    File.write!(db <> ".host-maintenance", "unexpected data")

    assert %{
             last_startup: :not_observed,
             transition: :inclusion_pending,
             maintenance: :unrecognized,
             directory: {:error, :enoent}
           } = Recovery.status(dir)

    assert File.read!(db <> ".host-maintenance") == "unexpected data"
  end

  test "durable markers are exclusive and uncertain maintenance blocks transitions", %{
    directory: directory,
    path: path
  } do
    marker = Directory.journal(path)
    bytes = "v1 acquiring read\n"
    assert :ok = Journal.create(marker, bytes)
    assert {:error, :eexist} = Journal.create(marker, "v1 acquiring write\n")
    assert File.read!(marker) == bytes
    assert {:error, :recovery_required} = Directory.pause(directory)
    assert :ok = Journal.remove(marker)
    assert Journal.absent?(marker)
    assert {:error, :enoent} = Journal.remove(marker)
    assert :ok = Directory.pause(directory)
    assert {:error, :busy} = Directory.get_node(256, directory)
    assert :ok = Directory.resume(directory)
    assert {:ok, %{id: 256}} = Directory.get_node(256, directory)
  end

  test "asynchronous snapshots cannot select another helper", %{directory: directory, path: path} do
    request = Directory.request_snapshot(:different_helper, :nodes, directory)
    assert {:reply, {:error, :controller_changed}} = :gen_server.wait_response(request, 1_000)
    refute_receive {:acquired, _}
    refute File.exists?(Directory.journal(path))

    request = Directory.request_snapshot(self(), {:node, 256}, directory)

    assert {:reply, {:ok, %{network: %{"nodeid" => 7}, nodes: [%{id: 256}], endpoints: rows}}} =
             :gen_server.wait_response(request, 1_000)

    assert Enum.map(rows, & &1["endpointid"]) == [0, 1]
    assert_receive {:acquired, _}
    assert_receive {:released, 42, false}
  end

  test "SQL failure rolls back every row and releases without reload", %{directory: directory} do
    assert {:error, :intentional} =
             Directory.transaction(directory, :write, fn db ->
               :ok = Sqlite3.execute(db, "UPDATE nodes SET wakeUp_interval=999")
               {:error, :intentional}
             end)

    assert_receive {:released, 42, false}

    assert {:ok, %{"wakeUp_interval" => 120}} =
             Directory.transaction(
               directory,
               :read,
               &Database.select_one(&1, "SELECT wakeUp_interval FROM nodes WHERE nodeid=256")
             )
  end

  test "read-only windows reject writes; interrupted journals fail closed", %{
    directory: directory,
    path: path
  } do
    assert {:error, _} =
             Directory.transaction(
               directory,
               :read,
               &Database.execute(&1, "DELETE FROM nodes", [])
             )

    # Physical read-only open flags, not just a mutable connection PRAGMA.
    assert {:ok, :ok} =
             Directory.transaction(directory, :read, fn db ->
               :ok = Sqlite3.execute(db, "PRAGMA query_only=OFF")
               assert {:error, _} = Sqlite3.execute(db, "DELETE FROM nodes")
               :ok
             end)

    File.write!(Directory.journal(path), "v1 committed\n")
    assert {:error, :recovery_required} = Directory.get_node(256, directory)
    assert {:error, :invalid_metadata} = Directory.edit_node(256, %{node_id: 2}, directory)
  end

  test "only exact interrupted read markers qualify for startup recovery", %{path: path} do
    journal = Directory.journal(path)
    assert {:ok, :normal} = Directory.startup_recovery(path)

    for bytes <- ["v1 acquiring read\n", "v1 acquiring read\nread-or-rollback\n"] do
      File.write!(journal, bytes)
      assert {:ok, {:read, ^bytes}} = Directory.startup_recovery(path)
      assert File.read!(journal) == bytes
    end

    for bytes <- [
          "",
          "v1 acquiring write\n",
          "v1 acquiring write\nread-or-rollback\n",
          "v1 acquiring read\ncommitted\n",
          "v1 acquiring read",
          "v2 acquiring read\n"
        ] do
      File.write!(journal, bytes)
      assert {:error, :directory_recovery_required} = Directory.startup_recovery(path)
      assert File.read!(journal) == bytes
    end

    read_marker = "v1 acquiring read\nread-or-rollback\n"
    File.write!(journal, read_marker)
    transition = path <> ".host-transition"
    File.write!(transition, "v1 reset pending\n")
    on_exit(fn -> File.rm(transition) end)
    assert {:error, :directory_recovery_required} = Directory.startup_recovery(path)

    assert {:error, :directory_recovery_required} =
             Directory.complete_startup_recovery(path, {:read, read_marker})

    File.write!(transition, "v1 inclusion pending\n")
    assert {:ok, {:inclusion, {:read, ^read_marker}}} = Directory.startup_recovery(path)
    File.rm!(journal)
    assert {:ok, {:inclusion, :normal}} = Directory.startup_recovery(path)
    File.write!(journal, "v1 acquiring write\ncommitted\n")
    assert {:error, :directory_recovery_required} = Directory.startup_recovery(path)
    assert File.read!(transition) == "v1 inclusion pending\n"
  end

  test "caller death cancels SQL owner without automatically resuming", %{
    directory: directory,
    path: path
  } do
    parent = self()

    caller =
      spawn(fn ->
        Directory.transaction(directory, :write, fn _db ->
          send(parent, {:inside_sql, self()})

          receive do
            :continue -> :ok
          end
        end)
      end)

    assert_receive {:inside_sql, worker}
    monitor = Process.monitor(worker)
    Process.exit(caller, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^worker, _}
    assert File.exists?(Directory.journal(path))
    refute_receive {:released, _, _}
    # The Directory process must observe definitive worker death before it
    # releases its reservation, independent of this test's own monitor.
    assert :ok = await_retirement(directory)
    assert {:error, :recovery_required} = Directory.pause(directory)
    assert {:error, :recovery_required} = Directory.get_node(256, directory)
  end

  defp await_retirement(directory, remaining \\ 100)
  defp await_retirement(_directory, 0), do: flunk("directory worker did not retire")

  defp await_retirement(directory, remaining) do
    if :sys.get_state(directory).active == nil do
      :ok
    else
      Process.sleep(10)
      await_retirement(directory, remaining - 1)
    end
  end
end
