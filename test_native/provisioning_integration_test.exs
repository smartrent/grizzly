defmodule Grizzly.NativeProvisioningIntegrationTest do
  use ExUnit.Case, async: false

  alias Grizzly.Backends.Zwrap, as: Backend
  alias Grizzly.Backends.Zwrap.Directory
  alias Grizzly.Report
  alias Grizzly.ZWave.Command
  alias Grizzly.ZWave.DSK

  @moduletag :zwrap_integration
  @moduletag timeout: 90_000

  setup do
    core =
      System.get_env("ZWAVE_CORE_ROOT") || System.get_env("ZWAVE_STACK_ROOT") ||
        Map.fetch!(Mix.Project.deps_paths(), :zipato_zwave_core)

    fake_root = Path.join(core, "tests/integration/fake_ncp")
    python = System.find_executable("python3") || raise "Python 3 required"
    {:ok, socket} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)

    dir =
      Path.join(
        System.tmp_dir!(),
        "grizzly-provisioning-#{System.pid()}-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    fixture = Path.join(dir, "fixture.json")

    # Import known cache facts, not a new production test hook or stochastic
    # SmartStart inclusion. Both IDs also exist in the simulator's NCP inventory.
    prepare = """
    import json, sys
    with open(sys.argv[1]) as source:
      fixture = json.load(source)
    fixture.update(controller_node_id=7, suc_node_id=7, rf_region=9)
    node = fixture['nodes'][0]
    fixture['nodes'] = [dict(node, node_id=id) for id in (2, 256, 4000)]
    fixture['nodes'].append(dict(node, node_id=310, capability=64, online=False))
    with open(sys.argv[2], 'w') as output:
      json.dump(fixture, output)
    """

    {_, 0} =
      System.cmd(python, [
        "-c",
        prepare,
        Path.join(fake_root, "fixtures/one_switch.json"),
        fixture
      ])

    fake =
      Port.open({:spawn_executable, to_charlist(python)}, [
        {:args,
         [
           "-u",
           Path.join(fake_root, "fake_ncp.py"),
           "--fixture",
           fixture,
           "--port",
           to_string(port)
         ]},
        {:line, 4096},
        :binary,
        :exit_status,
        :stderr_to_stdout
      ])

    {:os_pid, os_pid} = Port.info(fake, :os_pid)

    on_exit(fn ->
      if pid = Process.whereis(Grizzly.Supervisor), do: Supervisor.stop(pid)
      System.cmd("kill", ["-TERM", to_string(os_pid)], stderr_to_stdout: true)
      File.rm_rf!(dir)

      {:ok, pid} =
        Grizzly.Supervisor.start_link(
          Keyword.put(GrizzlyTest.Utils.default_options_args(), :zwrap_options,
            api: GrizzlyTest.ZwrapAPI,
            owner: self()
          )
        )

      Process.unlink(pid)
    end)

    assert_receive {^fake, {:data, {:eol, "Fake NCP listening on " <> _}}}, 5_000
    Supervisor.stop(Grizzly.Supervisor)

    opts =
      Keyword.merge(GrizzlyTest.Utils.default_options_args(),
        serial_port: "tcp://127.0.0.1:#{port}",
        associations_file: Path.join(dir, "associations.etf"),
        zwrap_options: [data_dir: dir, rf_region: :us_lr, node_probe_autostart_block: true]
      )

    controller = start_runtime(opts)
    %{controller: controller, opts: opts}
  end

  test "interrupted read leases recover on restart without resetting native stores", %{
    controller: c,
    opts: opts
  } do
    path = Backend.directory_options()[:path]
    journal = Directory.journal(path)
    identity = Map.drop(Backend.identity(), [:epoch])
    key_fingerprint = :crypto.hash(:sha256, :erlang.term_to_binary(Grizzly.network_keys()))
    dsk = DSK.new(<<99::128>>)

    assert {:ok, %Report{type: :ack_response}} =
             Grizzly.Network.set_node_provisioning(dsk, smart_start_inclusion_setting: :ignored)

    wrapped = Keyword.put(opts[:zwrap_options], :serial_port, opts[:serial_port])
    assert {:error, :persistence_busy} = Zwrap.start(wrapped)

    assert :ok =
             Zwrap.apply_node_interview(c, %{
               node_id: 310,
               mode: 2,
               endpoints: [%{endpoint_id: 0, endpoint_info: <<16, 1, 0x25>>}]
             })

    # Death of a real SQL reader freezes the old helper. Do not resume its
    # unknown lease. Stop the old supervisor, then recover with a new owner.
    parent = self()

    caller =
      spawn(fn ->
        Directory.transaction(Directory, :read, fn _db ->
          send(parent, :reading)
          Process.sleep(:infinity)
        end)
      end)

    assert_receive :reading, 2_000
    Process.exit(caller, :kill)
    assert File.read!(journal) == "v1 acquiring read\n"
    unsubscribe_runtime()
    Supervisor.stop(Grizzly.Supervisor)
    replacement = start_runtime(opts)
    assert replacement != c
    refute File.exists?(journal)
    assert Map.drop(Backend.identity(), [:epoch]) == identity
    assert {:ok, %{mode: _}} = Directory.get_node(310)

    # Also recover the exact marker observed on the Macaw: the SQL connection
    # closed, but shutdown interrupted the lease release/marker removal.
    unsubscribe_runtime()
    Supervisor.stop(Grizzly.Supervisor)
    File.write!(journal, "v1 acquiring read\nread-or-rollback\n")
    assert start_runtime(opts) != replacement
    refute File.exists?(journal)
    assert Map.drop(Backend.identity(), [:epoch]) == identity
    assert {:ok, %{mode: _}} = Directory.get_node(310)
    assert {:ok, [2, 7, 256, 310, 4000]} = Grizzly.Network.get_all_node_ids()
    assert {:ok, %Report{command: provision}} = Grizzly.Network.get_node_provisioning(dsk)
    assert Command.param!(provision, :dsk) == dsk

    assert :crypto.hash(:sha256, :erlang.term_to_binary(Grizzly.network_keys())) ==
             key_fingerprint
  end

  test "read recovery refuses mismatched persisted identity without clearing the database", %{
    opts: opts
  } do
    alias Exqlite.Sqlite3

    path = Backend.directory_options()[:path]
    journal = Directory.journal(path)
    unsubscribe_runtime()
    Supervisor.stop(Grizzly.Supervisor)
    marker = "v1 acquiring read\nread-or-rollback\n"
    File.write!(journal, marker)
    original = File.read!(path)
    # Use the same strict startup option as the backend and assert that the
    # helper cannot recreate or clear data to manufacture success.
    wrapped =
      Keyword.merge(opts[:zwrap_options],
        serial_port: opts[:serial_port],
        recover_read_only: true
      )

    for sql <- ["UPDATE network SET nodeid=1", "UPDATE network SET version_minor=99"] do
      File.write!(path, original)
      {:ok, db} = Sqlite3.open(path, mode: :readwrite)
      :ok = Sqlite3.execute(db, sql)
      :ok = Sqlite3.close(db)
      assert_recovery_refused(wrapped, path, journal, marker)
    end

    File.write!(path, "invalid database")
    assert_recovery_refused(wrapped, path, journal, marker)
    File.rm!(path)
    assert {:error, _} = Zwrap.start(wrapped)
    refute File.exists?(path)
    File.write!(path, original)

    config = Zwrap.Controller.resolve_core_paths(wrapped).core_conf_path
    original_config = File.read!(config)
    File.write!(config, binary_part(original_config, 0, 6))

    assert {:error, {:recovery_verification_failed, %{reason: :config_truncated}}} =
             Zwrap.start(wrapped)

    assert File.read!(journal) == marker
    assert byte_size(File.read!(config)) == 6
    File.rm!(config)
    assert_recovery_refused(wrapped, path, journal, marker)
    refute File.exists?(config)
  end

  test "classic/LR provisioning identity and opaque TLVs survive get, iteration and restart",
       context do
    vendor = <<0xFC, 100, :binary.copy(<<0x55>>, 100)::binary>>

    records = [
      {DSK.new(<<2::128>>), 2, :smart_start},
      {DSK.new(<<310::128>>), 310, :long_range},
      {DSK.new(<<99::128>>), 0, :smart_start}
    ]

    for {dsk, node, _} <- records, node != 0 do
      assert :ok =
               Zwrap.apply_node_interview(context.controller, %{
                 node_id: node,
                 mode: 2,
                 dsk: dsk.raw,
                 endpoints: [%{endpoint_id: 0, endpoint_info: <<16, 1, 0x72>>}]
               })
    end

    for {dsk, _, mode} <- records do
      assert {:ok, %Report{type: :ack_response}} =
               Grizzly.Network.set_node_provisioning(dsk,
                 bootstrapping_mode: mode,
                 smart_start_inclusion_setting: :ignored,
                 name_information: "cached node",
                 unknown: vendor
               )
    end

    check_records(records, vendor)

    # Keep the fake NCP alive while the old helper is stopped; reuse the same
    # native stores, not a copied record or a cross-backend conversion. Remove
    # this test's event registrations first: Registry subscribers are linked to
    # partitions, and intentional runtime shutdown must not terminate the test.
    for key <- Registry.keys(Grizzly.Events, self()), do: Registry.unregister(Grizzly.Events, key)
    Supervisor.stop(Grizzly.Supervisor)
    replacement = start_runtime(context.opts)
    assert replacement != context.controller
    check_records(records, vendor)
    assert Backend.identity().controller_id == 7
  end

  test "public inventory distinguishes NCP membership from persisted interviews and endpoints",
       %{controller: controller, opts: opts} do
    alias Grizzly.Backends.Zwrap.Directory
    alias Grizzly.Directory.Database

    assert {:ok, %Report{command: list}} = Grizzly.Network.get_node_ids(seq_number: 99)
    assert Command.param!(list, :controller_id) == 7
    assert Command.param!(list, :status) == :latest
    assert Command.param!(list, :seq_number) == 99
    assert Command.param!(list, :node_ids) == [2, 7, 256, 310, 4000]

    virtual =
      Grizzly.VirtualDevices.add_device!({:virtual, 310}, Grizzly.VirtualDevices.Thermostat)

    assert {:ok, [2, 7, 256, 310, 4000, ^virtual]} = Grizzly.all_node_ids()

    # Persist a stale RD row (99), a probe failure on a sleeper (310),
    # and an operational failure (2). None of these changes the NCP roster.
    for {node, mode} <- [{2, 2}, {99, 2}, {256, 3}, {310, 4}] do
      assert :ok =
               Zwrap.apply_node_interview(controller, %{
                 node_id: node,
                 mode: mode,
                 aggregated_endpoint_count: 1,
                 endpoints: [
                   %{endpoint_id: 0, endpoint_info: <<16, 1, 0x25, 0xEF, 0x20, 0xF1, 0, 0x86>>},
                   %{endpoint_id: 1, endpoint_info: <<16, 1, 0x25>>},
                   %{endpoint_id: 2, aggregation: <<1>>}
                 ]
               })
    end

    assert {:ok, :ok} =
             Directory.transaction(Directory, :write, fn db ->
               with :ok <-
                      Database.execute(
                        db,
                        "UPDATE nodes SET mode=514,state=15 WHERE nodeid IN (2,99)",
                        []
                      ) do
                 Database.execute(db, "UPDATE nodes SET state=14 WHERE nodeid IN (256,310)", [])
               end
             end)

    assert {:ok, %Report{command: failed}} =
             Grizzly.send_command(:gateway, :failed_node_list_get, seq_number: 3)

    assert Command.param!(failed, :node_ids) == [2, 256]
    assert Command.param!(failed, :operational_failed_node_ids) == [2]
    assert Command.param!(failed, :interview_failed_node_ids) == [256]
    assert Command.param!(failed, :unclassified_node_ids) == [310, 4000]
    assert {:ok, [2, 256]} = Grizzly.Network.report_failed_node_ids()
    assert {:ok, [2, 7, 256, 310, 4000, ^virtual]} = Grizzly.all_node_ids()
    assert {:ok, %{id: 99}} = Directory.get_node(99)

    assert {:ok, %Report{command: info}} = Grizzly.Node.get_info(310, max_age: :infinity)
    assert Command.param!(info, :status) == :not_responding
    assert Grizzly.Storage.get_node_info(310) == nil

    assert {:error, :incomplete_node_info} = endpoint_count(310)
    assert {:ok, :ok} = Directory.edit_node(310, %{state: 13})
    check_endpoints()

    assert {:ok, %Report{command: info}} = Grizzly.Node.get_info(310, max_age: :infinity)
    assert Command.param!(info, :status) == :ok
    assert %{command_classes: classes, listening?: false} = Grizzly.Storage.get_node_info(310)
    assert classes[:secure_supported] == [:version]

    assert {:ok, %Report{command: unknown}} = Grizzly.Node.get_info(98, max_age: :infinity)
    assert Command.param!(unknown, :status) == :unknown
    assert Grizzly.Storage.get_node_info(98) == nil
    assert {:error, :node_not_in_directory} = endpoint_count(98)

    refute_receive {:grizzly, :native_event,
                    %{event: :tx_observation, fields: %{node_id: 310, stage: :started}}}

    assert {:ok, %Report{command: own}} = Grizzly.Node.get_info(0, max_age: :infinity)
    assert Command.param!(own, :node_id) == 7
    assert Grizzly.Storage.get_node_info(0) == nil

    :ok = Grizzly.VirtualDevices.remove_device(virtual)
    for key <- Registry.keys(Grizzly.Events, self()), do: Registry.unregister(Grizzly.Events, key)
    Supervisor.stop(Grizzly.Supervisor)
    replacement = start_runtime(opts)
    assert replacement != controller
    assert {:ok, %Report{command: list}} = Grizzly.Network.get_node_ids()
    assert Command.param!(list, :node_ids) == [2, 7, 256, 310, 4000]
    assert {:ok, [2, 256]} = Grizzly.Network.report_failed_node_ids()
    check_endpoints()
  end

  defp endpoint_count(node) do
    Grizzly.send_command(:gateway, :network_management_multi_channel_end_point_get,
      seq_number: 4,
      node_id: node
    )
  end

  defp endpoint_capability(node, endpoint) do
    Grizzly.send_command(:gateway, :network_management_multi_channel_capability_get,
      seq_number: 5,
      node_id: node,
      end_point: endpoint
    )
  end

  defp check_endpoints() do
    assert {:ok, %Report{command: count}} = endpoint_count(310)
    assert Command.param!(count, :node_id) == 310
    assert Command.param!(count, :individual_end_points) == 1
    assert Command.param!(count, :aggregated_end_points) == 1
    assert {:ok, %Report{command: root}} = endpoint_capability(310, 0)
    assert Command.param!(root, :capabilities_known?)
    assert Command.param!(root, :command_classes)[:non_secure_supported] == [:switch_binary]
    assert Command.param!(root, :command_classes)[:non_secure_controlled] == [:basic]
    assert Command.param!(root, :command_classes)[:secure_supported] == [:version]
    assert {:ok, %Report{command: individual}} = endpoint_capability(310, 1)
    assert Command.param!(individual, :command_classes)[:non_secure_supported] == [:switch_binary]
    assert {:ok, %Report{command: aggregate}} = endpoint_capability(310, 2)
    assert Command.param!(aggregate, :aggregated_members) == [1]
    refute Command.param!(aggregate, :capabilities_known?)
    assert {:error, :endpoint_not_found} = endpoint_capability(310, 3)
  end

  defp check_records(records, vendor) do
    for {dsk, node, mode} <- records do
      assert {:ok, %Report{command: %{name: :node_provisioning_report} = command}} =
               Grizzly.Network.get_node_provisioning(dsk)

      check_metadata(command, dsk, node, mode, vendor)
      raw = dsk.raw

      assert_receive {:grizzly, :native_event,
                      %{event: :provision_report, fields: %{dsk: ^raw, tlv: tlv}}},
                     2_000

      status = if node == 0, do: 0, else: 1

      network =
        if node > 255,
          do: <<0x6E, 4, 0, status, node::16>>,
          else: <<0x6E, 4, node, status, 0::16>>

      assert :binary.match(tlv, network) != :nomatch
      assert :binary.match(tlv, vendor) != :nomatch
    end

    expected = Map.new(records, fn {dsk, node, mode} -> {dsk.raw, {node, mode}} end)
    assert iterate(255, expected, vendor, MapSet.new()) == MapSet.new(Map.keys(expected))
  end

  defp iterate(remaining, expected, vendor, seen) do
    assert {:ok, %Report{command: %{name: :node_provisioning_list_iteration_report} = command}} =
             Grizzly.Network.list_node_provisionings(remaining)

    dsk = Command.param!(command, :dsk)
    {node, mode} = Map.fetch!(expected, dsk.raw)
    refute MapSet.member?(seen, dsk.raw)
    check_metadata(command, dsk, node, mode, vendor)
    left = Command.param!(command, :remaining_count)
    assert left == map_size(expected) - MapSet.size(seen) - 1
    seen = MapSet.put(seen, dsk.raw)
    if left == 0, do: seen, else: iterate(left, expected, vendor, seen)
  end

  defp check_metadata(command, dsk, node, mode, vendor) do
    assert Command.param!(command, :dsk) == dsk
    metadata = Command.param!(command, :meta_extensions)

    assert metadata[:network_status] ==
             {node, if(node == 0, do: :not_in_network, else: :included)}

    assert metadata[:bootstrapping_mode] == mode
    assert metadata[:smart_start_inclusion_setting] == :ignored
    assert metadata[:name_information] == "cached node"
    assert {:unknown, vendor} in metadata
  end

  defp assert_recovery_refused(opts, path, journal, marker) do
    before = File.read!(path)
    assert {:error, _} = Zwrap.start(opts)
    assert File.read!(path) == before
    assert File.read!(journal) == marker
  end

  defp unsubscribe_runtime() do
    for key <- Registry.keys(Grizzly.Events, self()), do: Registry.unregister(Grizzly.Events, key)
  end

  defp start_runtime(opts) do
    {:ok, supervisor} = Grizzly.Supervisor.start_link(opts)
    Process.unlink(supervisor)
    controller = Backend.controller()
    await_idle(controller)
    Grizzly.subscribe(:native_event)
    controller
  end

  defp await_idle(controller, tries \\ 500)
  defp await_idle(_, 0), do: flunk("native initialization did not drain")

  defp await_idle(controller, tries) do
    if Zwrap.control(controller, :idle) == {:ok, <<1>>} do
      :ok
    else
      Process.sleep(20)
      await_idle(controller, tries - 1)
    end
  end
end
