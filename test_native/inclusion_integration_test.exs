defmodule Grizzly.NativeInclusionIntegrationTest do
  use ExUnit.Case, async: false

  alias Exqlite.Sqlite3
  alias Grizzly.Backends.Zwrap, as: Backend
  alias Grizzly.Backends.Zwrap.Directory
  alias Grizzly.Backends.Zwrap.Recovery
  alias Grizzly.Report
  alias Grizzly.ZWave.Command
  alias Grizzly.ZWave.DSK

  @moduletag :zwrap_integration
  @moduletag timeout: 60_000

  setup %{controller_id: id} = context do
    core =
      System.get_env("ZWAVE_CORE_ROOT") || System.get_env("ZWAVE_STACK_ROOT") ||
        Map.fetch!(Mix.Project.deps_paths(), :zipato_zwave_core)

    python = System.find_executable("python3") || raise "Python 3 required"
    http = free_port()
    serial = free_port()
    dir = Path.join(System.tmp_dir!(), "grizzly-inclusion-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    # Configure the existing simulator in-process, not a new production port operation.
    boot = """
    import sys
    sys.path.insert(0, sys.argv.pop(1))
    import fake_zwave_lab as lab
    node = int(sys.argv.pop(1))
    lab.BASE_FIXTURE.update(controller_node_id=node, suc_node_id=node, rf_region=9)
    if sys.argv.pop(1) == 'true':
        lab.BASE_FIXTURE['nodes'] = [{'node_id': 2, 'type': 'switch_binary',
            'online': False, 'included': True, 'capability': 64,
            'command_classes': [32, 37, 132, 114]}]
    if sys.argv.pop(1) == 'true':
        import threading, time
        from fake_ncp import FUNC_ID_ZW_REMOVE_NODE_FROM_NETWORK, REMOVE_NODE_ANY, REMOVE_NODE_MODE_MASK
        class ForeignExclusionNcp(lab.FakeNcp):
            foreign_removal = True

            def _remove_node_from_network(self, data):
                if not (self.foreign_removal and len(data) == 2 and data[1]
                        and data[0] & REMOVE_NODE_MODE_MASK == REMOVE_NODE_ANY):
                    return super()._remove_node_from_network(data)
                self.foreign_removal = False
                # Replay only the callback metadata observed on Macaw. The
                # 21-byte NIF is synthetic; no local device is being removed.
                def complete():
                    assert self.node_id_16bit
                    nif = bytes([4, 16, 1] + [37] * 18)
                    for status, body in [(1, b''), (2, b''), (3, nif), (6, nif)]:
                        self.send_request(FUNC_ID_ZW_REMOVE_NODE_FROM_NETWORK,
                            bytes([data[1], status]) + self._encode_node_id(0)
                            + bytes([len(body)]) + body)
                        time.sleep(0.05)
                threading.Timer(0.05, complete).start()
        lab.FakeNcp = ForeignExclusionNcp
    lab.main()
    """

    lab =
      Port.open({:spawn_executable, to_charlist(python)}, [
        {:args,
         [
           "-u",
           "-c",
           boot,
           Path.join(core, "scripts"),
           to_string(id),
           to_string(context[:mailbox_fixture] || false),
           to_string(context[:foreign_removal_fixture] || false),
           "--http-port",
           to_string(http),
           "--serial-port",
           to_string(serial)
         ]},
        {:line, 4096},
        :binary,
        :exit_status,
        :stderr_to_stdout
      ])

    {:os_pid, os_pid} = Port.info(lab, :os_pid)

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

    assert_receive {^lab, {:data, {:eol, "Fake Z-Wave lab listening on " <> _}}}, 5_000
    Supervisor.stop(Grizzly.Supervisor)

    opts =
      Keyword.merge(GrizzlyTest.Utils.default_options_args(),
        serial_port: "tcp://127.0.0.1:#{serial}",
        associations_file: Path.join(dir, "associations.etf"),
        inclusion_handler: self(),
        manufacturer_id: if(context[:application_fixture], do: 271),
        product_type: if(context[:application_fixture], do: 1),
        product_id: if(context[:application_fixture], do: 2),
        zwrap_options: [
          data_dir: dir,
          rf_region: :us_lr,
          node_probe_autostart_block: context[:mailbox_fixture] || false
        ]
      )

    {:ok, supervisor} = Grizzly.Supervisor.start_link(opts)
    Process.unlink(supervisor)
    Grizzly.subscribe(:native_event)
    assert Backend.identity().controller_id == id
    await_idle(Backend.controller())

    %{
      url: "http://127.0.0.1:#{http}",
      python: python,
      controller: Backend.controller(),
      opts: opts,
      directory_path: Path.join(dir, "resource_directory.db")
    }
  end

  @tag controller_id: 1
  test "explicit inclusion consumes the real wrapper byte-list event", context do
    post(context, "/api/network/add", ~s({"type":"switch_binary"}))
    post(context, "/api/network/learn", ~s({"index":0,"mode":"inclusion"}))
    assert :ok = Grizzly.Inclusions.add_node(mode: :node_add_any)

    assert_receive {:grizzly, :native_event,
                    %{
                      event: :inclusion_status,
                      fields: %{status: :done, node_id: 2, command_class_bytes: classes}
                    }},
                   30_000

    assert is_list(classes)

    assert_receive {:grizzly, :report, %Report{command: %{name: :node_add_status} = command}},
                   5_000

    assert Command.param!(command, :status) == :done
    assert :switch_binary in Command.param!(command, :command_classes)[:non_secure_supported]
    assert Backend.ready?()
    refute_receive {:grizzly, :report, %Report{command: %{name: :node_add_status}}}
    await_idle(context.controller)
    assert {:ok, [1, 2]} = Grizzly.all_node_ids()

    # Completion must have durably retired the transition before the report.
    # A subsequent interrupted read can then be recovered on the next boot.
    refute File.exists?(context.directory_path <> ".host-transition")
    assert {:ok, %{id: 2}} = Directory.get_node(2)
    identity = Map.drop(Backend.identity(), [:epoch])
    data_dir = Path.dirname(context.directory_path)
    # The facade refuses ordinary live supervision, and the standalone
    # wrapper also refuses the actual OS owner (even without Grizzly).
    assert {:error, :persistence_busy} = Recovery.audit(data_dir)
    assert {:error, :persistence_busy} = Zwrap.PersistenceAudit.audit(data_dir: data_dir)
    assert Backend.ready?()
    key_fingerprint = :crypto.hash(:sha256, :erlang.term_to_binary(Grizzly.network_keys()))
    provision_dsk = DSK.new(<<99::128>>)

    assert {:ok, %Report{type: :ack_response}} =
             Grizzly.Network.set_node_provisioning(provision_dsk,
               smart_start_inclusion_setting: :ignored
             )

    old_controller = context.controller
    for key <- Registry.keys(Grizzly.Events, self()), do: Registry.unregister(Grizzly.Events, key)
    Supervisor.stop(Grizzly.Supervisor)
    read_marker = Directory.journal(context.directory_path)
    transition = context.directory_path <> ".host-transition"
    File.write!(read_marker, "v1 acquiring read\nread-or-rollback\n")
    File.write!(transition, "v1 inclusion pending\n")

    # The exact pair from Macaw may be reconciled only by the strict helper.
    # Refuse missing or incomplete local records before normal initialization.
    original = File.read!(context.directory_path)

    wrapped =
      Keyword.merge(context.opts[:zwrap_options],
        serial_port: context.opts[:serial_port],
        recover_inclusion: true
      )

    for {sql, reason, node_id} <- [
          {"DELETE FROM nodes WHERE nodeid=2; DELETE FROM endpoints WHERE nodeid=1 AND endpointid=0",
           :membership_mismatch, 2},
          {"UPDATE nodes SET state=0 WHERE nodeid=2", :node_state, 2},
          {"UPDATE nodes SET mode=mode|256 WHERE nodeid=2", :node_deleted, 2},
          {"UPDATE network SET nodeid=7", :directory_identity, 1}
        ] do
      File.write!(context.directory_path, original)
      {:ok, db} = Sqlite3.open(context.directory_path, mode: :readwrite)
      :ok = Sqlite3.execute(db, sql)
      :ok = Sqlite3.close(db)
      changed = File.read!(context.directory_path)

      assert {:error, {:recovery_verification_failed, %{reason: ^reason, node_id: ^node_id}}} =
               Zwrap.start(wrapped)

      assert File.read!(context.directory_path) == changed
      assert File.read!(read_marker) == "v1 acquiring read\nread-or-rollback\n"
      assert File.read!(transition) == "v1 inclusion pending\n"
    end

    # The last mutation was a mismatched controller ID. Failed ordinary backend
    # startup must leave a console-readable reason after its process exits.
    assert {:error, {:error, {:recovery_verification_failed, %{reason: :directory_identity}}}} =
             GenServer.start(Backend, Grizzly.Options.new(context.opts), name: Backend)

    assert %{
             backend_running?: false,
             transition: :inclusion_pending,
             last_startup:
               {:error, {:recovery_verification_failed, %{reason: :directory_identity}}}
           } = Recovery.status(Path.dirname(context.directory_path))

    # A standalone read-only helper works even after ordinary startup has
    # failed, without contacting the controller or clearing the marker pair.
    files =
      [context.directory_path, read_marker, transition] ++
        Enum.map(["zw_conf.conf", "provisioning_list_store.dat"], &Path.join(data_dir, &1))

    fingerprints = Enum.map(files, &:crypto.hash(:sha256, File.read!(&1)))

    assert {:ok,
            %{
              scope: :persistence_only,
              radio: :not_inspected,
              configuration: :format_verified,
              provisioning: :header_verified,
              maintenance: :read_or_rollback,
              transition: :inclusion_pending,
              directory: {:ok, %{stored_controller_id: 7, record_node_ids: [1, 2]}}
            }} = Recovery.audit(data_dir)

    assert Enum.map(files, &:crypto.hash(:sha256, File.read!(&1))) == fingerprints
    refute Process.whereis(Backend)

    # Inspect a truncated configuration, not regenerate missing key slots.
    config = Path.join(data_dir, "zw_conf.conf")
    complete_config = File.read!(config)
    File.write!(config, binary_part(complete_config, 0, 6))
    assert {:ok, %{configuration: {:error, :config_truncated}}} = Recovery.audit(data_dir)
    assert File.stat!(config).size == 6
    File.write!(config, complete_config)

    # Even a real rollback-mode DB is not opened if transaction evidence
    # remains. The audit must neither recover nor discard the sidecar.
    sidecar = context.directory_path <> "-journal"
    File.write!(sidecar, "unresolved")
    assert {:ok, %{directory: {:error, :sqlite_recovery_pending}}} = Recovery.audit(data_dir)
    assert File.read!(sidecar) == "unresolved"
    File.rm!(sidecar)

    File.write!(context.directory_path, original)
    {:ok, db} = Sqlite3.open(context.directory_path, mode: :readwrite)
    :ok = Sqlite3.execute(db, "DELETE FROM endpoints WHERE nodeid=2 AND endpointid=0")
    :ok = Sqlite3.close(db)

    assert {:ok,
            %{
              directory:
                {:ok,
                 %{
                   stored_controller_id: 1,
                   missing_root_node_ids: [2],
                   stored_home_id: stored_home
                 }}
            }} = Recovery.audit(data_dir)

    assert stored_home == identity.home_id
    {:ok, supervisor} = Grizzly.Supervisor.start_link(context.opts)
    Process.unlink(supervisor)
    Grizzly.subscribe(:native_event)
    controller = Backend.controller()
    assert controller != old_controller
    await_idle(controller)
    assert Backend.ready?()
    assert Map.drop(Backend.identity(), [:epoch]) == identity

    assert :crypto.hash(:sha256, :erlang.term_to_binary(Grizzly.network_keys())) ==
             key_fingerprint

    assert {:ok, %Report{command: provision}} =
             Grizzly.Network.get_node_provisioning(provision_dsk)

    assert Command.param!(provision, :dsk) == provision_dsk
    refute File.exists?(Directory.journal(context.directory_path))
    refute File.exists?(context.directory_path <> ".host-transition")
    assert {:ok, [1, 2]} = Grizzly.Network.get_all_node_ids()
    assert {:ok, %{id: 2, state: :done}} = Directory.get_node(2)
    context = %{context | controller: controller}

    post(context, "/api/network/learn", ~s({"index":0,"mode":"exclusion"}))
    assert :ok = Grizzly.Inclusions.remove_node()

    assert_receive {:grizzly, :report, %Report{command: %{name: :node_remove_status} = removed}},
                   15_000

    assert Command.param!(removed, :status) == :done
    assert Command.param!(removed, :node_id) == 2
    await_idle(context.controller)
    assert {:ok, [1]} = Grizzly.all_node_ids()
    assert Grizzly.Storage.get_node_info(2) == nil
    assert Grizzly.Storage.get_node_inclusion_info(2) == nil
  end

  @tag controller_id: 7, mailbox_fixture: true
  test "missing root repair preserves a sleeping node and reinterviews on its actual wake",
       context do
    controller = context.controller

    assert :ok =
             Zwrap.apply_node_interview(controller, %{
               node_id: 2,
               mode: 4,
               wake_up_interval: 600,
               manufacturer_id: 271,
               product_type: 1,
               product_id: 2,
               dsk: <<99::128>>,
               endpoints: [%{endpoint_id: 0, endpoint_info: <<16, 1, 0x84, 0x72>>}]
             })

    assert :ok = Zwrap.unblock_node_probe(controller)
    await_idle(controller)
    assert {:ok, %{state: :done}} = Directory.get_node(7)
    identity = Map.drop(Backend.identity(), [:epoch])
    assert {:ok, %{id: 2, wake_up_interval: 600, dsk: %DSK{} = dsk}} = Directory.get_node(2)
    keys = :crypto.hash(:sha256, :erlang.term_to_binary(Grizzly.network_keys()))
    for key <- Registry.keys(Grizzly.Events, self()), do: Registry.unregister(Grizzly.Events, key)
    Supervisor.stop(Grizzly.Supervisor)
    path = context.directory_path
    read_marker = Directory.journal(path)
    transition = path <> ".host-transition"
    File.write!(read_marker, "v1 acquiring read\nread-or-rollback\n")
    File.write!(transition, "v1 inclusion pending\n")
    {:ok, db} = Sqlite3.open(path, mode: :readwrite)
    assert :ok = Sqlite3.execute(db, "DELETE FROM endpoints WHERE nodeid=2 AND endpointid=0")
    assert :ok = Sqlite3.close(db)

    # Recover with a normal unblocked probe configuration. The sensor is
    # still asleep; its placeholder must not be presented as interviewed.
    opts =
      Keyword.update!(
        context.opts,
        :zwrap_options,
        &Keyword.put(&1, :node_probe_autostart_block, false)
      )

    {:ok, supervisor} = Grizzly.Supervisor.start_link(opts)
    Process.unlink(supervisor)
    Grizzly.subscribe(:native_event)
    controller = Backend.controller()
    context = %{context | controller: controller}
    await_idle(controller)
    assert Backend.ready?()
    assert Map.drop(Backend.identity(), [:epoch]) == identity
    assert :crypto.hash(:sha256, :erlang.term_to_binary(Grizzly.network_keys())) == keys
    assert {:ok, [2, 7]} = Grizzly.Network.get_all_node_ids()

    assert {:ok, %{id: 2, wake_up_interval: 600, dsk: ^dsk, state: :probe_fail}} =
             Directory.get_node(2)

    assert {:ok, %Report{command: incomplete}} = Grizzly.Node.get_info(2, max_age: :infinity)
    assert Command.param!(incomplete, :status) == :not_responding
    refute Command.param!(incomplete, :interview_complete?)
    refute File.exists?(read_marker)
    refute File.exists?(transition)

    # Simulate power loss after the durable placeholder repair but before its
    # journal retirement. The next boot must accept the same incomplete record.
    for key <- Registry.keys(Grizzly.Events, self()), do: Registry.unregister(Grizzly.Events, key)
    Supervisor.stop(Grizzly.Supervisor)
    File.write!(read_marker, "v1 acquiring read\nread-or-rollback\n")
    File.write!(transition, "v1 inclusion pending\n")
    # A failed reinterview may have obtained a partial NIF but not completed
    # secure CC discovery. The next wake must retry even with nonblank data.
    {:ok, db} = Sqlite3.open(path, mode: :readwrite)

    :ok =
      Sqlite3.execute(db, "UPDATE endpoints SET info=X'100125' WHERE nodeid=2 AND endpointid=0")

    :ok = Sqlite3.close(db)
    {:ok, supervisor} = Grizzly.Supervisor.start_link(opts)
    Process.unlink(supervisor)
    Grizzly.subscribe(:native_event)
    controller = Backend.controller()
    context = %{context | controller: controller}
    await_idle(controller)

    assert {:ok, %{id: 2, wake_up_interval: 600, dsk: ^dsk, state: :probe_fail}} =
             Directory.get_node(2)

    refute File.exists?(read_marker)
    refute File.exists?(transition)

    wake_device(context)

    assert_receive {:grizzly, :native_event,
                    %{
                      event: :rd_probe_event,
                      fields: %{node_id: 2, event: :node_probed, helper_pid: ^controller}
                    }},
                   15_000

    await_idle(controller)
    assert {:ok, %Report{command: complete}} = Grizzly.Node.get_info(2, max_age: :infinity)
    assert Command.param!(complete, :status) == :ok
    assert Command.param!(complete, :interview_complete?)
    assert {:ok, %{id: 2, wake_up_interval: 600, dsk: ^dsk, state: :done}} = Directory.get_node(2)

    # A previously interviewed but currently failing member must still be
    # identifiable to application recovery. Construct that settled state
    # offline; no fabricated RF success or change to the health verdict.
    post(context, "/api/network/online", ~s({"index":0,"online":false}))
    for key <- Registry.keys(Grizzly.Events, self()), do: Registry.unregister(Grizzly.Events, key)
    Supervisor.stop(Grizzly.Supervisor)
    {:ok, db} = Sqlite3.open(path, mode: :readwrite)
    :ok = Sqlite3.execute(db, "UPDATE nodes SET state=15, mode=mode|512 WHERE nodeid=2")
    :ok = Sqlite3.close(db)
    {:ok, supervisor} = Grizzly.Supervisor.start_link(opts)
    Process.unlink(supervisor)
    await_idle(Backend.controller())
    assert {:ok, %Report{command: offline}} = Grizzly.Node.get_info(2, max_age: :infinity)
    assert Command.param!(offline, :status) == :not_responding
    assert Command.param!(offline, :interview_complete?)
    assert Command.param!(offline, :command_classes) == Command.param!(complete, :command_classes)

    # Construct the exact observed failed security state with a blank root.
    # A real reboot must report it independently of ordinary incomplete probes.
    Supervisor.stop(Grizzly.Supervisor)
    {:ok, db} = Sqlite3.open(path, mode: :readwrite)

    :ok =
      Sqlite3.execute(
        db,
        "UPDATE nodes SET state=14, probe_flags=1, properties_flags=properties_flags|2, security_flags=2, mode=3 WHERE nodeid=2; UPDATE endpoints SET info=X'',state=0 WHERE nodeid=2 AND endpointid=0"
      )

    :ok = Sqlite3.close(db)

    assert {:ok,
            %{
              directory:
                {:ok,
                 %{
                   record_node_ids: [2, 7],
                   stored_controller_id: 7,
                   security_failed_node_ids: [2],
                   missing_root_node_ids: [],
                   unsettled_node_ids: []
                 }}
            }} = Recovery.audit(Path.dirname(path))

    {:ok, supervisor} = Grizzly.Supervisor.start_link(opts)
    Process.unlink(supervisor)
    await_idle(Backend.controller())
    assert {:ok, %Report{command: failed}} = Grizzly.Node.get_info(2, max_age: :infinity)
    assert Command.param!(failed, :security_failed?)
    refute Command.param!(failed, :interview_complete?)
    assert Command.param!(failed, :granted_keys_mask) == 0
    assert {:ok, %Report{command: description}} = Grizzly.Node.get_description(2)
    assert description.params[:security_state] == :failed
    assert description.params[:granted_keys] == nil
    assert description.params[:command_classes] == []
    # Even explicit cache refresh must not turn a failed security exchange
    # into an ordinary reinterview (or start a new RF operation).
    assert {:ok, %Report{command: refreshed}} = Grizzly.Node.get_info(2, force_update: true)
    assert Command.param!(refreshed, :security_failed?)
    refute Command.param!(refreshed, :interview_complete?)
    assert {:ok, [2, 7]} = Grizzly.Network.get_all_node_ids()
    assert {:error, _} = Grizzly.send_command(2, :manufacturer_specific_get, [], timeout: 2_000)
  end

  @tag controller_id: 1, foreign_removal_fixture: true
  test "foreign exclusion reports done with node zero and leaves local membership intact",
       context do
    post(context, "/api/network/add", ~s({"type":"switch_binary"}))
    post(context, "/api/network/learn", ~s({"index":0,"mode":"inclusion"}))
    assert :ok = Grizzly.Inclusions.add_node(mode: :node_add_any)

    assert_receive {:grizzly, :report, %Report{command: %{name: :node_add_status} = added}},
                   30_000

    assert Command.param!(added, :status) == :done
    _ = :sys.get_state(Grizzly.InclusionServer)
    await_idle(context.controller)
    assert {:ok, [1, 2]} = Grizzly.all_node_ids()
    assert {:ok, %{id: 2}} = Directory.get_node(2)
    identity = Backend.identity()

    assert :ok = Grizzly.Inclusions.remove_node()

    assert_receive {:grizzly, :native_event,
                    %{
                      event: :node_remove_status,
                      fields: %{
                        result: :success,
                        node_id: 0,
                        status_code: 6,
                        cancelled: false,
                        operation_id: operation
                      }
                    }},
                   5_000

    assert_receive {:grizzly, :report, %Report{command: %{name: :node_remove_status} = removed}},
                   5_000

    assert Command.param!(removed, :status) == :done
    assert Command.param!(removed, :node_id) == 0
    assert Command.param!(removed, :operation_id) == operation
    refute Command.param!(removed, :cancelled?)
    _ = :sys.get_state(Grizzly.InclusionServer)
    assert Grizzly.inclusion_status() == :idle

    assert %{active: nil, last: %{operation_id: ^operation, outcome: :done}, fault: nil} =
             Backend.management_status()

    await_idle(context.controller)
    assert Backend.identity() == identity
    assert {:ok, [1, 2]} = Grizzly.Network.get_all_node_ids()
    assert {:ok, %{id: 2}} = Directory.get_node(2)
    refute File.exists?(context.directory_path <> ".host-transition")
    refute_receive {:grizzly, :report, %Report{command: %{name: :node_remove_status}}}

    # A subsequent real stop without removal progress still reports cancelled.
    assert :ok = Grizzly.Inclusions.remove_node()
    assert :ok = Grizzly.Inclusions.remove_node_stop()

    assert_receive {:grizzly, :report, %Report{command: %{name: :node_remove_status} = stopped}},
                   5_000

    assert Command.param!(stopped, :status) == :failed
    assert Command.param!(stopped, :cancelled?)
    assert Command.param!(stopped, :operation_id) > operation
    _ = :sys.get_state(Grizzly.InclusionServer)
    await_idle(context.controller)
    assert {:ok, [1, 2]} = Grizzly.Network.get_all_node_ids()
  end

  @tag controller_id: 1
  test "explicit S2 inclusion publishes and stores the granted keys from the actual helper",
       context do
    post(context, "/api/network/add", ~s({"type":"s2_switch_binary"}))
    post(context, "/api/network/learn", ~s({"index":0,"mode":"inclusion"}))
    assert :ok = Grizzly.Inclusions.add_node()

    assert_receive {:grizzly, :report, %Report{command: %{name: :node_add_keys_report}}},
                   15_000

    assert :ok = Grizzly.Inclusions.grant_keys([:s2_unauthenticated])

    assert_receive {:grizzly, :report, %Report{command: %{name: :node_add_dsk_report}}},
                   15_000

    assert :ok = Grizzly.Inclusions.set_input_dsk()

    assert_receive {:grizzly, :report, %Report{command: %{name: :node_add_status} = command}},
                   30_000

    assert Command.param!(command, :status) == :done
    assert Command.param!(command, :granted_keys) == [:s2_unauthenticated]
    assert Command.param!(command, :kex_fail_type) == :none
    _ = :sys.get_state(Grizzly.InclusionServer)
    assert %{granted_keys: [:s2_unauthenticated]} = Grizzly.Storage.get_node_inclusion_info(2)
    await_idle(context.controller)
    assert {:ok, %Report{command: cached}} = Grizzly.Node.get_info(2, max_age: :infinity)
    assert Command.param!(cached, :granted_keys_mask) == 1
    assert {:ok, %Report{command: description}} = Grizzly.Node.get_description(2)
    assert description.params[:security_state] == :known
    assert description.params[:granted_keys] == [:s2_unauthenticated]
  end

  @tag controller_id: 7
  test "autonomous LR completion stays observable without inventing a host request", context do
    dsk =
      post(
        context,
        "/api/network/add",
        ~s({"type":"s2_switch_binary","node_id":310,"requested_keys":2})
      )

    dsk =
      dsk
      |> String.split("-")
      |> Enum.map(&String.to_integer/1)
      |> Enum.map_join(&Base.encode16(<<&1::16>>))
      |> Base.decode16!()

    vendor = <<0xFC, 100, :binary.copy(<<0x55>>, 100)::binary>>
    assert :ok = Zwrap.add_provision(context.controller, dsk, <<0x6D, 1, 2, vendor::binary>>)
    post(context, "/api/network/learn", ~s({"index":0,"mode":"smartstart"}))

    assert_receive {:grizzly, :native_event,
                    %{
                      event: :inclusion_status,
                      fields: %{
                        status: :done,
                        node_id: 310,
                        command_class_bytes: classes,
                        granted_keys_mask: 2,
                        kex_fail_code: 0
                      }
                    }},
                   35_000

    assert is_list(classes)
    assert Backend.ready?()
    assert :sys.get_state(Backend).operations == %{}
    refute_receive {:grizzly, :report, %Report{command: %{name: :node_add_status}}}
    assert :ok = Zwrap.get_node_info(context.controller, 310)

    assert_receive {:grizzly, :native_event,
                    %{
                      event: :node_info_report,
                      fields: %{node_id: 310, status: :ok, command_class_bytes: bytes}
                    }},
                   5_000

    assert is_binary(bytes)
    Grizzly.subscribe(:raw_frame)
    # Native dispatch waits for the actual RD classification, not a host override.

    assert {:ok, %Report{command: %{name: :manufacturer_specific_report}}} =
             Grizzly.send_command(310, :manufacturer_specific_get, [], timeout: 10_000)

    assert_receive {:grizzly, :raw_frame,
                    %{
                      node_id: 310,
                      destination_node_id: 7,
                      source_endpoint: 0,
                      destination_endpoint: 0,
                      security_scheme: 2,
                      source_security_flags: flags,
                      frame: <<0x72, 5, _::binary>>
                    }},
                   5_000

    assert Bitwise.band(flags, 0x20) != 0
    dsk = DSK.new(dsk)

    for report <- [
          Grizzly.Network.get_node_provisioning(dsk),
          Grizzly.Network.list_node_provisionings(255)
        ] do
      assert {:ok, %Report{command: command}} = report
      assert Command.param!(command, :dsk) == dsk
      assert Command.param!(command, :meta_extensions)[:network_status] == {310, :included}
      assert {:unknown, vendor} in Command.param!(command, :meta_extensions)
    end
  end

  @tag controller_id: 7, application_fixture: true
  test "published NIF and secure application queries use the actual helper profile", context do
    assert {:ok, %Report{command: nif}} =
             Grizzly.send_command(:gateway, :application_node_info_get)

    classes = Command.param!(nif, :command_classes)
    assert :version in classes[:secure_supported]
    assert :manufacturer_specific in classes[:secure_supported]
    refute :zwaveplus_info in classes[:non_secure_supported]
    refute :zip in classes[:non_secure_supported]
    assert {:ok, %Report{command: version}} = Grizzly.send_command(:gateway, :version_get)
    assert Grizzly.ZWave.to_binary(version) == <<0x86, 0x12, 7, 7, 18, 8, 0>>

    assert {:ok, %Report{command: identity}} =
             Grizzly.send_command(:gateway, :manufacturer_specific_get)

    assert Grizzly.ZWave.to_binary(identity) == <<0x72, 5, 271::16, 1::16, 2::16>>
    # The published NIF is the bytes actually submitted to the NCP, not the RD
    # record or a list reconstructed solely from decoder modules.
    assert {:ok,
            <<1, 3, generic, specific, _::binary-size(11), count, public::binary-size(count),
              _::binary>>} = Zwrap.control(context.controller, :application_info)

    assert serial_nif(context) ==
             Base.encode16(<<0x03, generic, specific, count, public::binary>>)

    dsk = post(context, "/api/network/add", ~s({"type":"s2_switch_binary","requested_keys":4}))

    dsk =
      dsk
      |> String.split("-")
      |> Enum.map(&String.to_integer/1)
      |> Enum.map_join(&Base.encode16(<<&1::16>>))
      |> Base.decode16!()

    assert :ok = Zwrap.add_provision(context.controller, dsk, <<0x6D, 1, 1>>)
    post(context, "/api/network/learn", ~s({"index":0,"mode":"smartstart"}))

    assert_receive {:grizzly, :native_event,
                    %{
                      event: :inclusion_status,
                      fields: %{status: :done, node_id: 2, granted_keys_mask: 4, kex_fail_code: 0}
                    }},
                   35_000

    # The completed inclusion report is sufficient for these device queries;
    # the SmartStart middleware guard can remain active after completion.

    Grizzly.subscribe(:raw_frame)
    assert :ok = Zwrap.subscribe(context.controller)

    for {payload, summary} <- [
          {"8611", "Version Report"},
          {"7204", "Manufacturer Specific Report"},
          {"861386", "Version Command Class Report"}
        ] do
      post(context, "/api/network/report", ~s({"index":0,"payload":"#{payload}"}))
      expected = Base.decode16!(payload)

      received =
        receive do
          {:grizzly, :raw_frame, %{frame: ^expected} = received} -> received
        after
          5_000 ->
            {trace, _} =
              System.cmd(
                context.python,
                [
                  "-c",
                  "import sys,urllib.request; print(urllib.request.urlopen(sys.argv[1]).read().decode())",
                  context.url <> "/api/logs/zwave"
                ],
                stderr_to_stdout: true
              )

            IO.puts("Application query failure trace: " <> trace)
            flunk("missing application query #{payload}")
        end

      assert received.security_scheme == 3
      assert_receive {:zwrap, :send_data_appl_complete, %{context: nil, status: :ok}}, 5_000
      wait_until(fn -> reply_logged?(context, summary) end, 100)
    end
  end

  @tag controller_id: 7, mailbox_fixture: true
  test "upstream sleeping queue, deadlines and session holds through the real helper", context do
    assert :ok =
             Zwrap.apply_node_interview(context.controller, %{
               node_id: 2,
               mode: 4,
               endpoints: [%{endpoint_id: 0, endpoint_info: <<16, 1, 0x84, 0x72>>}]
             })

    first =
      Task.async(fn ->
        Grizzly.send_command(2, :manufacturer_specific_get, [], timeout: 3_000)
      end)

    wait_until(fn -> mailbox(context).queued == 1 end)
    assert wire_count(context, "72 04") == 0
    wake_device(context)
    assert {:ok, %Report{command: %{name: :manufacturer_specific_report}}} = Task.await(first)
    wait_until(fn -> not mailbox(context).awake end, 600)
    assert wire_count(context, "84 08") == 1

    {:ok, session} =
      Grizzly.Connection.open(2, mode: :async, unnamed: true, session_commands: [:battery_report])

    post(context, "/api/network/online", ~s({"index":0,"online":false}))

    second =
      Task.async(fn ->
        Grizzly.send_command(2, :manufacturer_specific_get, [], timeout: 3_000)
      end)

    wait_until(fn -> mailbox(context).queued == 1 end)
    wake_device(context)
    assert {:ok, %Report{command: %{name: :manufacturer_specific_report}}} = Task.await(second)
    Process.sleep(3_500)
    assert mailbox(context).leased
    assert wire_count(context, "84 08") == 1
    GenServer.stop(session)
    wait_until(fn -> not mailbox(context).awake end, 600)
    assert wire_count(context, "84 08") == 2

    post(context, "/api/network/online", ~s({"index":0,"online":false}))

    assert {:ok, %Report{type: :timeout}} =
             Grizzly.send_command(2, :manufacturer_specific_get, [], timeout: 250)

    wait_until(fn -> mailbox(context).queued == 0 end)
    wake_device(context)
    Process.sleep(350)
    assert wire_count(context, "72 04") == 2

    assert {:ok, %Report{command: %{name: :manufacturer_specific_report}}} =
             Grizzly.send_command(2, :manufacturer_specific_get, [], timeout: 3_000)
  end

  @tag controller_id: 7, mailbox_fixture: true
  test "maintenance freezes native mailbox admission and preserves cancellation", context do
    controller = context.controller
    assert :ok = Zwrap.subscribe(controller)

    assert :ok =
             Zwrap.apply_node_interview(controller, %{
               node_id: 2,
               mode: 4,
               endpoints: [%{endpoint_id: 0, endpoint_info: <<16, 1, 0x84, 0x72>>}]
             })

    deadline = System.monotonic_time(:millisecond) + 5_000
    assert {:ok, token} = Zwrap.mailbox_submit(controller, 2, <<0x72, 4>>, :cancelled, deadline)
    assert {:ok, %{queued: 1}} = Zwrap.mailbox_status(controller, 2)
    assert {:ok, lease} = Zwrap.maintenance_acquire(controller)
    assert :ok = Zwrap.mailbox_release(controller, token)
    refute_receive {:zwrap, :send_data_appl_complete, %{context: :cancelled}}, 100
    assert :ok = Zwrap.maintenance_release(controller, lease, false)

    assert_receive {:zwrap, :send_data_appl_complete,
                    %{context: :cancelled, status: :mailbox_cancelled}},
                   2_000

    wait_until(fn -> mailbox(context).queued == 0 end)
    wake_device(context)
    Process.sleep(350)
    assert wire_count(context, "72 04") == 0
  end

  defp mailbox(context) do
    {:ok, status} = Zwrap.mailbox_status(context.controller, 2)
    status
  end

  defp wake_device(context) do
    post(context, "/api/network/online", ~s({"index":0,"online":true}))
    post(context, "/api/network/report", ~s({"index":0,"payload":"8407"}))
  end

  defp serial_nif(context) do
    script = """
    import json, sys, urllib.request
    with urllib.request.urlopen(sys.argv[1], timeout=5) as response:
      events = json.load(response)
    print([e['payload'].replace(' ', '') for e in events if
           e['direction'] == 'rx' and e['summary'] == 'REQ 0x03'][-1])
    """

    {output, 0} =
      System.cmd(context.python, ["-c", script, context.url <> "/api/logs/serial"],
        stderr_to_stdout: true
      )

    String.trim(output)
  end

  defp reply_logged?(context, summary) do
    script = """
    import json, sys, urllib.request
    with urllib.request.urlopen(sys.argv[1], timeout=5) as response:
      events = json.load(response)
    print(any(e['direction'] == 'controller->node' and e['summary'] ==
              'S2 Message Encapsulation [' + sys.argv[2] + ']' for e in events))
    """

    {output, 0} =
      System.cmd(context.python, ["-c", script, context.url <> "/api/logs/zwave", summary],
        stderr_to_stdout: true
      )

    String.trim(output) == "True"
  end

  defp wire_count(context, payload) do
    script = """
    import json, sys, urllib.request
    with urllib.request.urlopen(sys.argv[1], timeout=5) as response:
      events = json.load(response)
    print(sum(e['direction'] == 'controller->node' and e['dst'] == '2' and
              e['payload'] == sys.argv[2] for e in events))
    """

    {output, 0} =
      System.cmd(
        context.python,
        ["-c", script, context.url <> "/api/logs/zwave", payload],
        stderr_to_stdout: true
      )

    String.to_integer(String.trim(output))
  end

  defp wait_until(fun, tries \\ 100)
  defp wait_until(_, 0), do: flunk("native mailbox did not progress")

  defp wait_until(fun, tries) do
    unless fun.() do
      Process.sleep(10)
      wait_until(fun, tries - 1)
    end
  end

  defp post(context, path, body) do
    script = """
    import json, sys, urllib.request
    req = urllib.request.Request(sys.argv[1], data=sys.argv[2].encode(),
      headers={'Content-Type':'application/json'})
    with urllib.request.urlopen(req, timeout=5) as response:
      value = json.load(response)
    assert value['ok'], value
    print(value.get('device', {}).get('dsk', ''))
    """

    {output, 0} =
      System.cmd(context.python, ["-c", script, context.url <> path, body],
        stderr_to_stdout: true
      )

    String.trim(output)
  end

  defp await_idle(controller, tries \\ 300)
  defp await_idle(_controller, 0), do: flunk("native initialization did not drain")

  defp await_idle(controller, tries) do
    if Zwrap.control(controller, :idle) == {:ok, <<1>>} do
      :ok
    else
      Process.sleep(20)
      await_idle(controller, tries - 1)
    end
  end

  defp free_port() do
    {:ok, socket} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    port
  end
end
