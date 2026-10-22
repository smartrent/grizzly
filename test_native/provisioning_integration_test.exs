defmodule Grizzly.NativeProvisioningIntegrationTest do
  use ExUnit.Case, async: false

  alias Grizzly.Backends.Zwrap, as: Backend
  alias Grizzly.Report
  alias Grizzly.ZWave.Command
  alias Grizzly.ZWave.DSK

  @moduletag :zwrap_integration
  @moduletag timeout: 90_000

  setup do
    core = System.get_env("ZWAVE_CORE_ROOT") || Path.expand("../../zipato-zwave-core", __DIR__)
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
    fixture['nodes'] = [dict(node, node_id=2), dict(node, node_id=310)]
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
