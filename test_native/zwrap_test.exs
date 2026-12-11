defmodule Grizzly.Backends.ZwrapTest do
  use ExUnit.Case, async: false

  alias Grizzly.Backends.Zwrap, as: Backend
  alias Grizzly.Backends.Zwrap.Directory
  alias Grizzly.Backends.Zwrap.Management
  alias Grizzly.Connections.AsyncConnection
  alias Grizzly.Connections.SyncConnection
  alias Grizzly.Report
  alias Grizzly.ZWave.Command
  alias Grizzly.ZWave.Commands
  alias Grizzly.ZWave.DSK
  alias GrizzlyTest.ZwrapAPI, as: API

  @moduletag skip: Grizzly.Backend.name() != :zwrap

  setup do
    Supervisor.stop(Grizzly.Supervisor)

    associations =
      Path.join(
        System.tmp_dir!(),
        "grizzly-zwrap-assoc-#{System.pid()}-#{System.unique_integer([:positive])}"
      )

    data_dir = associations <> "-data"
    File.mkdir_p!(data_dir)

    opts =
      Keyword.merge(GrizzlyTest.Utils.default_options_args(),
        backend: :zwrap,
        associations_file: associations,
        serial_port: "/dev/test-controller",
        inclusion_handler: self(),
        zwrap_options: [api: API, owner: self(), data_dir: data_dir]
      )

    {:ok, supervisor} = Grizzly.Supervisor.start_link(opts)
    Process.unlink(supervisor)

    on_exit(fn ->
      if pid = Process.whereis(Grizzly.Supervisor), do: Supervisor.stop(pid)
      File.rm(associations)
      File.rm_rf!(data_dir)

      {:ok, pid} =
        Grizzly.Supervisor.start_link(
          Keyword.put(GrizzlyTest.Utils.default_options_args(), :zwrap_options,
            api: GrizzlyTest.ZwrapAPI,
            owner: self()
          )
        )

      Process.unlink(pid)
    end)

    %{controller: Backend.controller()}
  end

  test "backend selection bypasses gateway, sockets and readiness polling" do
    assert Grizzly.options().backend == :zwrap
    assert Grizzly.ready?()
    assert_receive {:zwrap_started, opts}
    assert opts[:serial_port] == "/dev/test-controller"
    assert Process.whereis(Grizzly.ZIPGateway.Supervisor) == nil
    assert Process.whereis(Grizzly.ZIPGateway.ReadyChecker) == nil
    assert Process.whereis(Grizzly.UnsolicitedServer) == nil
    assert Grizzly.Options.new().backend == :zwrap
    assert_raise ArgumentError, fn -> Grizzly.Options.new(backend: :unknown) end
  end

  test "inventory reports keep full node IDs, local identity and list freshness", %{controller: c} do
    task = Task.async(fn -> Grizzly.Network.get_node_ids(seq_number: 19) end)
    assert_receive {:native_call, :get_node_list, []}

    API.emit(c, :node_list_report, %{
      result: :success,
      list_status: :no_guarantee,
      controller_id: 1,
      node_ids: [1, 232, 256, 4000]
    })

    assert {:ok, %Report{command: report}} = Task.await(task)
    assert report.name == :node_list_report
    assert Command.param!(report, :seq_number) == 19
    assert Command.param!(report, :controller_id) == 1
    assert Command.param!(report, :status) == :outdated
    assert Command.param!(report, :node_ids) == [1, 232, 256, 4000]
  end

  test "recovery inventory requires a completed local description and fresh membership", %{
    controller: c
  } do
    fields = recovery_info(1)
    task = Task.async(fn -> Grizzly.Network.recovery_inventory() end)
    assert_receive {:native_call, :get_node_info, [1, 15]}
    API.emit(c, :node_info_report, %{fields | interview_complete?: false})
    assert {:error, :interview_pending} = Task.await(task)
    refute_receive {:native_call, :get_node_list, []}, 50

    task = Task.async(fn -> Grizzly.Network.recovery_inventory() end)
    assert_receive {:native_call, :get_node_info, [1, 15]}
    API.emit(c, :node_info_report, fields)
    assert_receive {:native_call, :get_node_list, []}

    API.emit(c, :node_list_report, %{
      result: :success,
      list_status: :no_guarantee,
      controller_id: 1,
      node_ids: [1, 9]
    })

    assert {:error, :inventory_outdated} = Task.await(task)

    task = Task.async(fn -> Grizzly.Network.recovery_inventory() end)
    assert_receive {:native_call, :get_node_info, [1, 15]}
    API.emit(c, :node_info_report, fields)
    assert_receive {:native_call, :get_node_list, []}
    emit_recovery_members(c, [1, 9])
    assert {:ok, %{controller_id: 1, node_ids: [1, 9]}} = Task.await(task)
  end

  test "recovery descriptions distinguish pending, offline and failed security", %{controller: c} do
    fields = %{recovery_info(9) | result: :error, status: :not_responding}
    task = Task.async(fn -> Grizzly.Node.get_description(9) end)
    assert_receive {:native_call, :get_node_info, [9, 15]}
    API.emit(c, :node_info_report, %{fields | interview_complete?: false})
    assert {:error, :interview_pending} = Task.await(task)
    refute_receive {:native_call, :get_node_list, []}, 50

    for {info, security, keys} <- [
          {fields, :known, [:s0, :s2_access_control]},
          {%{fields | interview_complete?: false, security_failed?: true, granted_keys_mask: 0},
           :failed, nil}
        ] do
      task = Task.async(fn -> Grizzly.Node.get_description(9) end)
      assert_receive {:native_call, :get_node_info, [9, 15]}
      API.emit(c, :node_info_report, info)
      assert_receive {:native_call, :get_node_list, []}
      emit_recovery_members(c, [1, 9])
      assert {:ok, %Report{command: report}} = Task.await(task)
      assert report.params[:status] == :not_responding
      assert report.params[:security_state] == security
      assert report.params[:granted_keys] == keys
      if security == :failed, do: assert(report.params[:command_classes] == [])
    end

    task = Task.async(fn -> Grizzly.Node.get_description(9) end)
    assert_receive {:native_call, :get_node_info, [9, 15]}
    API.emit(c, :node_info_report, fields)
    assert_receive {:native_call, :get_node_list, []}
    emit_recovery_members(c, [1])
    assert {:error, :node_unknown} = Task.await(task)

    # An intervening actual management retirement invalidates the observation,
    # even if the new network still contains the same numeric node ID.
    task = Task.async(fn -> Grizzly.Node.get_description(9) end)
    assert_receive {:native_call, :get_node_info, [9, 15]}
    API.emit(c, :node_info_report, fields)
    assert_receive {:native_call, :get_node_list, []}
    API.emit(c, :management_event, %{active: false, operation_id: 7, kind: :inclusion})
    emit_recovery_members(c, [1, 9])
    assert {:error, :controller_changed} = Task.await(task)
  end

  defp emit_recovery_members(controller, ids) do
    API.emit(controller, :node_list_report, %{
      result: :success,
      list_status: :latest_list,
      controller_id: 1,
      node_ids: ids
    })
  end

  defp recovery_info(node_id) do
    %{
      node_id: node_id,
      result: :success,
      status: :ok,
      interview_complete?: true,
      security_failed?: false,
      age: 0,
      capability: 128,
      security: 0,
      granted_keys_mask: 132,
      basic_device_class: 4,
      generic_device_class: 16,
      specific_device_class: 1,
      command_class_bytes: <<0x25, 0xF1, 0, 0x86>>
    }
  end

  test "node info age mapping, partial results and late callback ownership", %{controller: c} do
    task = Task.async(fn -> Grizzly.Node.get_info(310, force_update: true, timeout: 100) end)
    assert_receive {:native_call, :get_node_info, [310, 0]}
    assert {:ok, %Report{type: :timeout}} = Task.await(task)
    assert {:error, :busy} = Grizzly.Node.get_info(310, max_age: :infinity)
    assert {:error, :busy} = Grizzly.Network.get_node_ids()

    fields = %{
      node_id: 310,
      result: :error,
      status: :not_responding,
      interview_complete?: false,
      security_failed?: false,
      age: 7,
      capability: 0,
      security: 0,
      granted_keys_mask: 2,
      basic_device_class: 4,
      generic_device_class: 16,
      specific_device_class: 1,
      command_class_bytes: <<0x25, 0xF1, 0, 0x86>>
    }

    API.emit(c, :node_info_report, %{fields | node_id: 2})
    assert Backend.ready?()
    assert {:error, :busy} = Grizzly.Node.get_info(310, max_age: :infinity)
    API.emit(c, :node_info_report, fields)
    assert Backend.ready?()

    task = Task.async(fn -> Grizzly.Node.get_info(310, max_age: :infinity) end)
    assert_receive {:native_call, :get_node_info, [310, 15]}
    API.emit(c, :node_info_report, fields)
    assert {:ok, %Report{command: report}} = Task.await(task)
    assert Command.param!(report, :status) == :not_responding
    assert Command.param!(report, :age) == 7
    assert Command.param!(report, :node_id) == 310
    assert Command.param!(report, :command_classes)[:secure_supported] == [:version]
    assert Grizzly.Storage.get_node_info(310) == nil

    # A completed cached interview remains usable even if current RF health
    # says not responding. It is not an incomplete or unknown description.
    task = Task.async(fn -> Grizzly.Node.get_info(310, max_age: :infinity) end)
    assert_receive {:native_call, :get_node_info, [310, 15]}
    API.emit(c, :node_info_report, %{fields | interview_complete?: true})
    assert {:ok, %Report{command: report}} = Task.await(task)
    assert Command.param!(report, :status) == :not_responding
    assert Command.param!(report, :interview_complete?)
    assert Grizzly.Storage.get_node_info(310) == nil

    task = Task.async(fn -> Grizzly.Node.get_info(310, max_age: 4) end)
    assert_receive {:native_call, :get_node_info, [310, 4]}

    API.emit(c, :node_info_report, %{
      fields
      | status: :ok,
        result: :success,
        interview_complete?: true
    })

    assert {:ok, %Report{command: report}} = Task.await(task)
    assert Command.param!(report, :status) == :ok
    stored = Grizzly.Storage.get_node_info(310)
    assert stored.command_classes[:secure_supported] == [:version]

    task = Task.async(fn -> Grizzly.Node.get_info(310) end)
    assert_receive {:native_call, :get_node_info, [310, 5]}
    API.emit(c, :node_info_report, %{fields | status: :unknown, command_class_bytes: <<>>})
    assert {:ok, %Report{command: report}} = Task.await(task)
    assert Command.param!(report, :status) == :unknown
    assert Grizzly.Storage.get_node_info(310) == stored
  end

  test "inventory errors are not empty successful reports", %{controller: c} do
    for {fields, error} <- [
          {%{result: :error, list_status: :unknown, controller_id: 1, node_ids: []},
           :inventory_unavailable},
          {%{result: :success, list_status: :latest_list, controller_id: 7, node_ids: [1, 7]},
           :invalid_node_list},
          {%{result: :success, list_status: :latest_list, controller_id: 1, node_ids: [1, 233]},
           :invalid_node_list}
        ] do
      task = Task.async(fn -> Grizzly.Network.get_all_node_ids() end)
      assert_receive {:native_call, :get_node_list, []}
      API.emit(c, :node_list_report, fields)
      assert {:error, ^error} = Task.await(task)
    end

    task = Task.async(fn -> Grizzly.Network.report_failed_node_ids() end)
    assert_receive {:native_call, :get_node_list, []}

    API.emit(c, :node_list_report, %{
      result: :success,
      list_status: :no_guarantee,
      controller_id: 1,
      node_ids: [1, 2]
    })

    assert {:error, :inventory_outdated} = Task.await(task)

    task = Task.async(fn -> Grizzly.Network.report_failed_node_ids() end)
    assert_receive {:native_call, :get_node_list, []}

    API.emit(c, :node_list_report, %{
      result: :success,
      list_status: :latest_list,
      controller_id: 1,
      node_ids: [1, 2]
    })

    # The fixture refuses maintenance. The query may not read SQL anyway or
    # replace unavailable failure facts with an empty list.
    assert {:error, :busy} = Task.await(task)

    assert {:error, :busy} =
             Grizzly.send_command(:gateway, :network_management_multi_channel_end_point_get,
               seq_number: 3,
               node_id: 2
             )

    assert {:error, :invalid_endpoint} =
             Grizzly.send_command(:gateway, :network_management_multi_channel_capability_get,
               seq_number: 3,
               node_id: 2,
               end_point: 128
             )

    assert {:error, :invalid_max_age} = Grizzly.Node.get_info(2, max_age: 16)
    assert {:error, :invalid_node_id} = Grizzly.Node.get_info(233)
    assert :sys.get_state(Backend).operations == %{}
    refute_receive {:native_call, :mailbox_submit, _}
  end

  test "directory reads keep the backend responsive and retire after logical timeout", %{
    controller: c
  } do
    API.defer_maintenance(c)

    task =
      Task.async(fn ->
        Grizzly.send_command(
          :gateway,
          :network_management_multi_channel_end_point_get,
          [seq_number: 1, node_id: 2],
          timeout: 100
        )
      end)

    assert_receive {:maintenance_waiting, worker}
    assert Backend.identity().controller_id == 1
    assert {:ok, %Report{type: :timeout}} = Task.await(task)
    assert {:error, :busy} = Grizzly.Network.get_node_ids()
    assert {:error, :busy} = Grizzly.send_command(:gateway, :default_set, seq_number: 3)
    send(worker, :continue_maintenance)

    # The backend's asynchronous SQL request (not the original caller) owns the
    # lease attempt. Wait for its actual reply before admitting the next query.
    await_inventory_retired()
    assert Backend.ready?()
    task = Task.async(fn -> Grizzly.Network.get_node_ids() end)
    assert_receive {:native_call, :get_node_list, []}

    API.emit(c, :node_list_report, %{
      controller_id: 1,
      list_status: :latest_list,
      result: :success,
      node_ids: [1, 2]
    })

    assert {:ok, %Report{command: %{name: :node_list_report}}} = Task.await(task)
  end

  test "inclusion cannot overtake a directory worker before its journal exists", %{controller: c} do
    parent = self()
    state = :sys.get_state(Backend)
    original = :sys.get_state(Directory).controller

    # Hold the reader before it creates its journal. Merely checking the
    # filenames in Backend.submit does not serialize this window.
    :sys.replace_state(Directory, fn directory ->
      %{
        directory
        | controller: fn ->
            send(parent, {:resolving_directory_owner, self()})

            receive do
              :continue -> c
            end
          end
      }
    end)

    reader = Task.async(fn -> Directory.get_node(2) end)
    assert_receive {:resolving_directory_owner, worker}
    refute File.exists?(Directory.journal(state.path))
    API.result(c, {:error, :maintenance_active})

    assert {:error, :busy} =
             Grizzly.send_command(:gateway, :node_add, seq_number: 1, mode: :node_add_any)

    refute_receive {:native_call, :start_unsecure_inclusion, []}
    refute File.exists?(state.path <> ".host-transition")
    send(worker, :continue)
    assert {:error, :busy} = Task.await(reader)
    :sys.replace_state(Directory, &%{&1 | controller: original})
    API.result(c, :ok)
    assert Backend.ready?()
  end

  test "maintenance rejection is a known non-submission, not a pending inclusion", %{
    controller: c
  } do
    path = :sys.get_state(Backend).path <> ".host-transition"
    API.result(c, {:error, :maintenance_active})

    assert {:error, :maintenance_active} =
             Grizzly.send_command(:gateway, :node_add, seq_number: 1, mode: :node_add_any)

    assert_receive {:native_call, :start_unsecure_inclusion, []}
    refute File.exists?(path)
    assert Backend.ready?()
    refute :sys.get_state(Directory).paused
  end

  test "SET uses raw command-class bytes and native TX completion", %{controller: c} do
    task =
      Task.async(fn ->
        Grizzly.send_command(2, :switch_binary_set, [target_value: :on], transmission_stats: true)
      end)

    assert_receive {:native_call, :mailbox_submit, [2, <<0x25, 1, _::binary>>, context, _]}

    API.emit(c, :send_data_appl_complete, %{
      context: context,
      status: :ok,
      tx_report: %{transmit_ticks: 7}
    })

    assert {:ok, %Report{type: :ack_response, acknowledged: true, transmission_stats: stats}} =
             Task.await(task)

    assert stats[:native_tx_report] == %{transmit_ticks: 7}
  end

  test "native pipeline observations stay separate from overlapping host counters", %{
    controller: c
  } do
    alias Grizzly.Backends.Zwrap.Statistics

    Grizzly.subscribe(:native_event)

    fields = %{
      coverage: :application_pipeline,
      id: 1,
      node_id: 3000,
      source_node_id: 7,
      source_endpoint: 12,
      destination_endpoint: 127,
      frame_length: 3,
      requested_security_scheme: 0xFE
    }

    for stage <- [:queued, :started, :abort_requested] do
      API.emit(c, :tx_observation, Map.merge(fields, %{stage: stage, status: nil}))
    end

    completed = Map.merge(fields, %{stage: :completed, status: :ok, status_code: 0})
    API.emit(c, :tx_observation, completed)
    assert_receive {:grizzly, :native_event, %{event: :tx_observation, fields: ^completed}}
    assert Backend.ready?()
    stats = Statistics.snapshot()
    assert stats.coverage == :application_only
    assert stats.nodes == %{}
    assert stats.native_tx.coverage == :application_pipeline

    assert %{
             queued: 1,
             started: 1,
             abort_requested: 1,
             tx_success: 1,
             tx_failure: 0,
             cancelled_queued: 0,
             last_tx: ^completed
           } = stats.native_tx.nodes[3000]

    # Active abort intent did not count as a confirmed cancellation or failure.
    Statistics.record(3000, :tx_success)
    Statistics.record_native(Map.merge(fields, %{id: 2, stage: :cancelled_queued}))
    Statistics.record_native(Map.merge(fields, %{id: 3, stage: :completed, status: :no_ack}))
    assert %{tx_success: 1} = Statistics.snapshot().nodes[3000]

    assert %{tx_success: 1, tx_failure: 1, cancelled_queued: 1} =
             Statistics.snapshot().native_tx.nodes[3000]

    Statistics.reset()
    assert Statistics.snapshot().native_tx.nodes == %{}
    assert Statistics.snapshot().nodes == %{}
  end

  test "GET waits for decoded report rather than completing on TX ACK", %{controller: c} do
    task = Task.async(fn -> Grizzly.send_command(2, :switch_binary_get) end)
    assert_receive {:native_call, :mailbox_submit, [2, <<0x25, 2>>, context, _]}
    API.emit(c, :send_data_appl_complete, %{context: context, status: :verified})
    assert Task.yield(task, 20) == nil
    frame(c, 2, <<0x25, 3, 0xFF>>)

    assert {:ok,
            %Report{type: :command, command: %{name: :switch_binary_report}, acknowledged: true}} =
             Task.await(task)
  end

  test "native failure retries once, stale callbacks cannot acknowledge a retry", %{controller: c} do
    task =
      Task.async(fn ->
        Grizzly.send_command(2, :switch_binary_set, [target_value: :off], retries: 1)
      end)

    assert_receive {:native_call, :mailbox_submit, [2, _, first, _]}
    API.emit(c, :send_data_appl_complete, %{context: first, status: :no_ack})
    assert_receive {:native_call, :mailbox_submit, [2, _, second, _]}
    assert first != second
    API.emit(c, :send_data_appl_complete, %{context: first, status: :ok})
    assert Task.yield(task, 20) == nil
    API.emit(c, :send_data_appl_complete, %{context: second, status: :fail})
    assert {:error, :nack_response} = Task.await(task)
  end

  test "queue rejection and timeout clean up requests", %{controller: c} do
    API.result(c, {:error, :queue_full})
    assert {:error, :queue_full} = Grizzly.send_command(2, :switch_binary_get)
    API.result(c, :ok)
    assert_receive {:native_call, :mailbox_submit, _}

    assert {:ok, %Report{type: :timeout}} =
             Grizzly.send_command(2, :switch_binary_get, [], timeout: 10)

    assert_receive {:native_call, :mailbox_submit, [2, _, old_context, _]}
    assert_receive {:native_call, :mailbox_release, [_token]}
    # Logical timeout is not RF cancellation. Only the genuine late callback
    # releases the slot for another request of this node/class.
    API.emit(c, :send_data_appl_complete, %{context: old_context, status: :ok})

    # Force the mailbox-first ordering without depending on scheduler timing.
    assert {:ok, %Report{command_ref: ref}} =
             Grizzly.send_command(2, :switch_binary_get, [],
               mode: :async,
               retries: 2,
               timeout: 2_000
             )

    assert_receive {:native_call, :mailbox_submit, [2, _, {connection, ^ref, attempt}, _]}
    send(connection, {:backend_failure, ref, make_ref(), :mailbox_expired})
    assert AsyncConnection.request_alive?(connection, ref)
    send(connection, {:backend_failure, ref, attempt, :mailbox_expired})
    assert_receive {:grizzly, :report, %Report{command_ref: ^ref, type: :timeout}}
    refute AsyncConnection.request_alive?(connection, ref)
    refute_receive {:native_call, :mailbox_submit, [2, _, {^connection, ^ref, _}, _]}
    send(connection, {:backend_failure, ref, attempt, :mailbox_expired})
    refute_receive {:grizzly, :report, %Report{command_ref: ^ref}}
    assert Backend.ready?()
  end

  test "initial sync and async dispatch queue time counts against timeout" do
    for mode <- [:sync, :async] do
      {:ok, conn} = Grizzly.Connection.open(2, mode: mode, unnamed: true, owner: self())
      :ok = :sys.suspend(conn)
      command = Commands.create!(:switch_binary_set, target_value: :on)

      task =
        Task.async(fn ->
          if mode == :sync,
            do: SyncConnection.send_command(conn, command, timeout: 30),
            else: async_timeout(conn, command)
        end)

      wait_submission(conn)
      Process.sleep(60)
      :ok = :sys.resume(conn)

      if mode == :sync do
        assert {:ok, %Report{type: :timeout}} = Task.await(task)
      else
        assert {ref, %Report{command_ref: ref, type: :timeout}} = Task.await(task)
      end

      refute_receive {:native_call, :mailbox_submit, [2, _, _, _]}
      GenServer.stop(conn)
    end
  end

  test "last transport admission rechecks deadlines for RF and local management" do
    for name <- [:switch_binary_set, :default_set] do
      :ok = :sys.suspend(Backend)

      task =
        Task.async(fn ->
          case name do
            :switch_binary_set -> Grizzly.send_command(2, name, [target_value: :on], timeout: 30)
            :default_set -> Grizzly.send_command(:gateway, name, [seq_number: 1], timeout: 30)
          end
        end)

      wait_submission(Backend)
      Process.sleep(60)
      :ok = :sys.resume(Backend)
      assert {:ok, %Report{type: :timeout}} = Task.await(task)
      refute_receive {:native_call, :mailbox_submit, _}
      refute_receive {:native_call, :set_default, _}
      assert :sys.get_state(Backend).operations == %{}
    end
  end

  test "zero budget and retries after deadline do not admit another attempt", %{controller: c} do
    assert {:ok, %Report{type: :timeout}} =
             Grizzly.send_command(2, :switch_binary_get, [], timeout: 0)

    refute_receive {:native_call, :mailbox_submit, _}

    task =
      Task.async(fn ->
        Grizzly.send_command(2, :switch_binary_get, [], timeout: 100, retries: 1)
      end)

    assert_receive {:native_call, :mailbox_submit, [2, _, {conn, ref, _} = context, _]}
    :ok = :sys.suspend(conn)
    API.emit(c, :send_data_appl_complete, %{context: context, status: :no_ack})
    :sys.get_state(Backend)
    Process.sleep(120)
    :ok = :sys.resume(conn)
    assert {:ok, %Report{type: :timeout, command_ref: ^ref}} = Task.await(task)
    refute_receive {:native_call, :mailbox_submit, _}
  end

  test "retries preserve budget and stale timer generations cannot complete fresh work", %{
    controller: c
  } do
    task =
      Task.async(fn ->
        Grizzly.send_command(2, :switch_binary_get, [], timeout: 2_000, retries: 1)
      end)

    assert_receive {:native_call, :mailbox_submit, [2, _, {conn, ref, _} = first, _]}
    deadline = :sys.get_state(conn).requests[ref].opts[:deadline_at]
    API.emit(c, :send_data_appl_complete, %{context: first, status: :no_ack})
    assert_receive {:native_call, :mailbox_submit, [2, _, {^conn, ^ref, _} = second, _]}
    assert second != first
    assert :sys.get_state(conn).requests[ref].opts[:deadline_at] == deadline
    send(conn, {:timeout, ref, deadline - 1})
    assert AsyncConnection.request_alive?(conn, ref)
    API.emit(c, :send_data_appl_complete, %{context: second, status: :ok})
    frame(c, 2, <<0x25, 3, 0xFF>>)
    assert {:ok, %Report{type: :command}} = Task.await(task)
    send(conn, {:timeout, ref, deadline})
    refute_receive {:grizzly, :report, %Report{command_ref: ^ref}}
  end

  defp async_timeout(conn, command) do
    {:ok, ref} = AsyncConnection.send_command(conn, command, timeout: 30)

    receive do
      {:grizzly, :report, report} -> {ref, report}
    after
      1_000 -> flunk("missing async timeout")
    end
  end

  defp wait_submission(server, attempts \\ 1_000)
  defp wait_submission(_server, 0), do: flunk("request did not reach suspended process")

  defp wait_submission(server, attempts) do
    pid = GenServer.whereis(server)
    {:messages, messages} = Process.info(pid, :messages)

    if Enum.any?(messages, &match?({:"$gen_call", _, _}, &1)) do
      :ok
    else
      Process.sleep(1)
      wait_submission(server, attempts - 1)
    end
  end

  test "async references support cancellation", %{controller: c} do
    assert {:ok, %Report{command_ref: ref}} =
             Grizzly.send_command(2, :switch_binary_get, [], mode: :async)

    assert_receive {:native_call, :mailbox_submit, [2, _, context, _]}
    assert AsyncConnection.request_alive?(2, ref)
    assert :ok = AsyncConnection.stop_command(2, ref)
    refute AsyncConnection.request_alive?(2, ref)
    API.emit(c, :send_data_appl_complete, %{context: context, status: :ok})
    refute_receive {:grizzly, :report, %Report{command_ref: ^ref}}
  end

  test "concurrent sync and async requests receive a matching report only once", %{controller: c} do
    sync = Task.async(fn -> Grizzly.send_command(2, :battery_get) end)
    assert_receive {:native_call, :mailbox_submit, [2, _, _, _]}

    assert {:ok, %Report{command_ref: ref}} =
             Grizzly.send_command(2, :switch_binary_get, [], mode: :async)

    assert_receive {:native_call, :mailbox_submit, [2, _, _, _]}
    frame(c, 2, <<0x25, 3, 0xFF>>)

    assert_receive {:grizzly, :report,
                    %Report{command_ref: ^ref, command: %{name: :switch_binary_report}}}

    frame(c, 2, <<0x80, 3, 80>>)
    assert {:ok, %Report{command: %{name: :battery_report}}} = Task.await(sync)
  end

  test "destination endpoint uses Multi Channel, not Z/IP encapsulation", %{controller: c} do
    task = Task.async(fn -> Grizzly.send_command(2, :switch_binary_get, [], destination: 3) end)
    assert_receive {:native_call, :mailbox_submit, [2, <<0x60, 0x0D, 0, 3, 0x25, 2>>, _, _]}
    frame(c, 2, <<0x25, 3, 0xFF>>, 3)
    assert {:ok, %Report{type: :command}} = Task.await(task)
  end

  test "supervision handlers and encapsulation are reused", %{controller: c} do
    task =
      Task.async(fn ->
        Grizzly.send_command(2, :switch_binary_set, [target_value: :on], supervision?: true)
      end)

    assert_receive {:native_call, :mailbox_submit,
                    [2, <<0x6C, 1, properties, _::binary>>, context, _]}

    API.emit(c, :send_data_appl_complete, %{context: context, status: :ok})
    session = Bitwise.band(properties, 0x3F)
    frame(c, 2, <<0x6C, 2, session, 0xFF, 0>>)
    assert {:ok, %Report{command: %{name: :supervision_report}}} = Task.await(task)
  end

  test "unsolicited frames use existing event handling and generate raw supervision replies", %{
    controller: c
  } do
    Grizzly.subscribe(:battery_report)
    frame(c, 2, <<0x80, 3, 50>>)

    assert_receive {:grizzly, :report,
                    %Report{type: :unsolicited, node_id: 2, command: %{name: :battery_report}}}

    frame(c, 2, <<0x6C, 1, 1, 3, 0x80, 3, 51>>)
    assert_receive {:grizzly, :report, %Report{type: :unsolicited}}

    assert_receive {:native_call, :send_data_appl_with_options,
                    [2, <<0x6C, 2, _::binary>>, nil, _]}

    frame(c, 2, <<0x6C, 1, 2, 3, 0x80, 3, 52>>, 3)

    assert_receive {:native_call, :send_data_appl_with_options,
                    [2, <<0x6C, 2, _::binary>>, nil, opts]}

    assert opts[:destination_endpoint] == 3
  end

  test "S2 inclusion preserves Grizzly's user interaction flow", %{controller: c} do
    assert :ok = Grizzly.Inclusions.add_node()
    assert_receive {:native_call, :start_secure_inclusion, []}
    API.emit(c, :inclusion_keys_report, %{request_csa: false, requested_keys_mask: 4})
    assert_receive {:grizzly, :report, %Report{command: %{name: :node_add_keys_report}}}
    assert :ok = Grizzly.Inclusions.grant_keys([:s2_access_control])
    assert_receive {:native_call, :grant_inclusion_keys, [[:s2_access], [csa: false]]}
    API.emit(c, :inclusion_dsk_report, %{reserved_dsk_len: 2, dsk: <<0::128>>})
    assert_receive {:grizzly, :report, %Report{command: %{name: :node_add_dsk_report}}}
    assert :ok = Grizzly.Inclusions.set_input_dsk(DSK.new(<<12345::16, 0::112>>))
    assert_receive {:native_call, :accept_authenticated_dsk, [12345]}

    API.emit(c, :inclusion_status, %{
      status: :done,
      result: :success,
      node_id: 2,
      properties1: 0x80,
      properties2: 0,
      basic_device_class: 4,
      generic_device_class: 16,
      specific_device_class: 1,
      command_class_bytes: [0x25],
      granted_keys_mask: 132,
      kex_fail_code: 0
    })

    assert_receive {:grizzly, :report, %Report{command: %{name: :node_add_status} = cmd}}
    assert Command.param!(cmd, :node_id) == 2
    assert Command.param!(cmd, :granted_keys) == [:s0, :s2_access_control]
    assert Command.param!(cmd, :kex_fail_type) == :none
    :sys.get_state(Grizzly.InclusionServer)
    assert Grizzly.inclusion_status() == :idle
    assert %{granted_keys: [:s0, :s2_access_control]} = Grizzly.Storage.get_node_inclusion_info(2)
  end

  test "terminal inclusion events use byte lists and malformed events retain ownership", %{
    controller: c
  } do
    Grizzly.subscribe(:native_event)
    assert :ok = Grizzly.Inclusions.add_node()

    base = %{
      status: :done,
      node_id: 2,
      properties1: 0x80,
      properties2: 0,
      basic_device_class: 4,
      generic_device_class: 16,
      specific_device_class: 1,
      command_class_bytes: []
    }

    for bad <- [<<0x25>>, [256], [-1], [[0x25]], [0x25 | :invalid_tail], List.duplicate(1, 36)] do
      API.emit(c, :inclusion_status, %{base | command_class_bytes: bad})

      assert_receive {:grizzly, :native_event,
                      %{event: :native_error, fields: %{reason: :invalid_inclusion_event}}}

      assert Map.has_key?(:sys.get_state(Backend).operations, :inclusion)
      assert Backend.ready?()
    end

    API.emit(c, :inclusion_status, %{base | status: :security_failed})
    assert_receive {:grizzly, :report, %Report{command: %{name: :node_add_status} = report}}
    assert Command.param!(report, :status) == :security_failed
    assert Command.param!(report, :command_classes)[:non_secure_supported] == []
    API.emit(c, :inclusion_status, base)
    :sys.get_state(Backend)
    refute_receive {:grizzly, :report, %Report{command: %{name: :node_add_status}}}
    assert Backend.ready?()
  end

  test "native failure with an empty class list stays a terminal failure" do
    ref = make_ref()

    entry = %{
      pid: self(),
      ref: ref,
      operation_id: 1,
      command: Commands.create!(:node_add, seq_number: 3)
    }

    state = %{operations: %{inclusion: entry}, path: :sys.get_state(Backend).path, fault: nil}
    :ok = Backend.prepare_management(state, :inclusion)

    fields = %{
      operation_id: 1,
      status: :failed,
      node_id: 0,
      properties1: 0,
      properties2: 0,
      basic_device_class: 0,
      generic_device_class: 0,
      specific_device_class: 0,
      command_class_bytes: []
    }

    state = Management.handle_event(state, :inclusion_status, fields)
    assert %{operations: %{inclusion: %{terminal: {:report, _}}}} = state
    refute_receive {:backend_report, ^ref, _}

    assert %{operations: %{}} =
             Management.handle_event(state, :management_event, %{operation_id: 1, active: false})

    assert_receive {:backend_report, ^ref, command}
    assert Command.param!(command, :status) == :failed
    assert Command.param!(command, :node_id) == 0
  end

  test "abort stops logical inclusion and exclusion without leaving timers", %{controller: c} do
    assert :ok = Grizzly.Inclusions.add_node()
    assert :ok = Grizzly.Inclusions.add_node_stop()
    assert_receive {:native_call, :abort_inclusion, []}
    refute_receive {:grizzly, :report, %Report{command: %{name: :node_add_status}}}, 30
    assert Grizzly.inclusion_status() in [:node_add_stopping, :node_adding, :waiting_s2_keys]
    emit_cancelled(c, :inclusion_status)
    assert_receive {:grizzly, :report, %Report{command: %{name: :node_add_status}}}
    :sys.get_state(Grizzly.InclusionServer)
    assert Grizzly.inclusion_status() == :idle
    assert :ok = Grizzly.Inclusions.remove_node()
    assert_receive {:native_call, :start_exclusion, []}
    API.emit(c, :node_remove_status, %{result: :success, node_id: 2})
    assert_receive {:grizzly, :report, %Report{command: %{name: :node_remove_status}}}
    :sys.get_state(Grizzly.InclusionServer)
    assert Grizzly.inclusion_status() == :idle
  end

  test "controller reset, failed removal and provisioning map back to command reports", %{
    controller: c
  } do
    task = Task.async(fn -> Grizzly.Network.reset_controller(notify: false) end)
    assert_receive {:native_call, :set_default, []}
    API.emit(c, :set_default, %{result: :success, home_id: <<1, 2, 3, 4>>})
    assert {:ok, %Report{command: %{name: :default_set_complete}}} = Task.await(task)
    task = Task.async(fn -> Grizzly.Network.remove_failed_node(node_id: 300) end)
    assert_receive {:native_call, :remove_failed_node, [300]}
    API.emit(c, :failed_node_remove_status, %{result: :success, node_id: 300})
    assert {:ok, %Report{command: %{name: :failed_node_remove_status}}} = Task.await(task)
    dsk = DSK.new(<<1::128>>)
    assert {:ok, %Report{type: :ack_response}} = Grizzly.Network.set_node_provisioning(dsk, [])
    assert_receive {:native_call, :add_provision, [raw, <<>>]}
    task = Task.async(fn -> Grizzly.Network.get_node_provisioning(dsk) end)
    assert_receive {:native_call, :get_provision, [^raw]}
    API.emit(c, :provision_report, %{dsk: raw, dsk_length: 16})
    assert {:ok, %Report{command: %{name: :node_provisioning_report}}} = Task.await(task)
  end

  test "failed reset preserves application data; confirmed late reset reconciles identity", %{
    controller: c
  } do
    Grizzly.Storage.put(["reset_test"], :keep)
    task = Task.async(fn -> Grizzly.Network.reset_controller(notify: false) end)
    assert_receive {:native_call, :set_default, []}
    API.emit(c, :set_default, %{result: :error, home_id: <<1, 2, 3, 4>>})
    assert {:ok, %Report{command: failed}} = Task.await(task)
    assert Command.param!(failed, :status) == :busy
    assert Grizzly.Storage.get(["reset_test"]) == :keep

    epoch = Backend.epoch()

    assert {:ok, %Report{type: :timeout}} =
             Grizzly.send_command(:gateway, :default_set, [seq_number: 1], timeout: 20)

    assert_receive {:native_call, :set_default, []}
    refute Backend.ready?()
    assert Grizzly.Storage.get(["reset_test"]) == :keep
    API.emit(c, :set_default, %{result: :success, home_id: <<5, 6, 7, 8>>})
    assert Backend.ready?()
    assert Backend.epoch() != epoch
    assert Grizzly.home_id() == "05060708"
    assert Grizzly.Storage.get(["reset_test"]) == nil
  end

  test "late management reports cannot complete another operation", %{controller: c} do
    :ok = Grizzly.Storage.put(["node", "2", "info"], :retire)
    :ok = Grizzly.Storage.put(["node", "3", "info"], :preserve)
    task = Task.async(fn -> Grizzly.Network.remove_failed_node(node_id: 2) end)
    assert_receive {:native_call, :remove_failed_node, [2]}
    old = :sys.get_state(Backend).operations.failed_remove.operation_id
    assert Grizzly.Storage.get_node_info(2) == :retire
    API.emit(c, :failed_node_remove_status, %{result: :success, node_id: 2})
    assert {:ok, %Report{command: %{name: :failed_node_remove_status}}} = Task.await(task)
    assert Grizzly.Storage.get_node_info(2) == nil
    task = Task.async(fn -> Grizzly.Network.remove_failed_node(node_id: 3) end)
    assert_receive {:native_call, :remove_failed_node, [3]}
    API.emit(c, :failed_node_remove_status, %{operation_id: old, result: :success, node_id: 2})
    assert Task.yield(task, 30) == nil
    assert {:error, :busy} = Backend.stop_native()
    API.emit(c, :failed_node_remove_status, %{result: :error, node_id: 3})
    assert {:ok, %Report{command: cmd}} = Task.await(task)
    assert Command.param!(cmd, :node_id) == 3
    assert Grizzly.Storage.get_node_info(3) == :preserve
  end

  test "uncertain destructive operation prevents automatic helper restart", %{controller: c} do
    assert_receive {:zwrap_started, _}
    task = Task.async(fn -> Grizzly.Network.reset_controller(notify: false) end)
    assert_receive {:native_call, :set_default, []}
    path = :sys.get_state(Backend).path <> ".host-transition"
    assert File.exists?(path)
    Process.exit(c, :kill)
    assert {:error, :backend_down} = Task.await(task)
    assert Backend.management_status().fault == :management_recovery_required
    refute Backend.ready?()
    assert File.exists?(path)
    assert {:error, :busy} = Backend.start_native()
    refute_receive {:zwrap_started, _}, 50
  end

  test "unsupported operations return errors, never fall back to ZIP", %{controller: _c} do
    assert {:error, :unsupported_backend_operation} = Grizzly.send_binary(2, <<0, 1>>)

    assert {:error, :unsupported_backend_command} =
             Grizzly.send_command(:gateway, :learn_mode_set, seq_number: 1)

    assert {:error, :unsupported_backend_command} = Grizzly.Inclusions.learn_mode()
    :sys.get_state(Grizzly.InclusionServer)
    assert Grizzly.inclusion_status() == :idle
    assert Backend.ready?()
  end

  test "native controller death releases pending synchronous callers", %{controller: c} do
    task = Task.async(fn -> Grizzly.send_command(2, :switch_binary_get) end)
    assert_receive {:native_call, :mailbox_submit, _}
    Process.exit(c, :kill)
    assert {:error, :backend_down} = Task.await(task)
    assert_receive {:zwrap_started, _}
  end

  test "context-free operations remain reserved after client timeout", %{controller: c} do
    assert {:ok, command} = Commands.create(:default_set, seq_number: 1)
    {:ok, _} = Grizzly.Connection.open(:gateway)

    assert {:ok, %Report{type: :timeout}} =
             Grizzly.Connection.send_command(:gateway, command, timeout: 10)

    assert_receive {:native_call, :set_default, []}
    assert {:error, :busy} = Grizzly.Connection.send_command(:gateway, command, timeout: 10)
    API.emit(c, :set_default, %{result: :success, home_id: <<1, 2, 3, 4>>})
    assert Backend.ready?()
    task = Task.async(fn -> Grizzly.Connection.send_command(:gateway, command) end)
    assert_receive {:native_call, :set_default, []}
    API.emit(c, :set_default, %{result: :success, home_id: <<1, 2, 3, 4>>})
    assert {:ok, %Report{type: :command}} = Task.await(task)
  end

  test "unsecure inclusion, unauthenticated DSK and exclusion abort use native calls", %{
    controller: c
  } do
    assert :ok = Grizzly.Inclusions.add_node(mode: :node_add_any)
    assert_receive {:native_call, :start_unsecure_inclusion, []}
    API.emit(c, :inclusion_dsk_report, %{reserved_dsk_len: 0, dsk: <<0::128>>})
    assert_receive {:grizzly, :report, %Report{command: %{name: :node_add_dsk_report}}}
    assert :ok = Grizzly.Inclusions.set_input_dsk(DSK.new(<<0::128>>))
    assert_receive {:native_call, :accept_unauthenticated_dsk, []}
    assert :ok = Grizzly.Inclusions.add_node_stop()
    assert_receive {:native_call, :abort_inclusion, []}
    refute_receive {:grizzly, :report, %Report{command: %{name: :node_add_status}}}, 30
    emit_cancelled(c, :inclusion_status)
    assert_receive {:grizzly, :report, %Report{command: %{name: :node_add_status}}}
    :sys.get_state(Grizzly.InclusionServer)
    assert :ok = Grizzly.Inclusions.remove_node()
    assert :ok = Grizzly.Inclusions.remove_node_stop()
    assert_receive {:native_call, :abort_exclusion, []}
    refute_receive {:grizzly, :report, %Report{command: %{name: :node_remove_status}}}, 30
    emit_cancelled(c, :node_remove_status)
    assert_receive {:grizzly, :report, %Report{command: %{name: :node_remove_status}}}
    :sys.get_state(Grizzly.InclusionServer)
    assert Grizzly.inclusion_status() == :idle
  end

  test "rejecting S2 grants aborts the native inclusion and completes its original request", %{
    controller: c
  } do
    assert :ok = Grizzly.Inclusions.add_node()
    API.emit(c, :inclusion_keys_report, %{request_csa: false, requested_keys_mask: 4})
    assert_receive {:grizzly, :report, %Report{command: %{name: :node_add_keys_report}}}

    command =
      Commands.create!(:node_add_keys_set,
        seq_number: 1,
        accept: false,
        csa: false,
        granted_keys: []
      )

    assert {:ok, _ref} = AsyncConnection.send_command(1, command)
    assert_receive {:native_call, :abort_inclusion, []}
    refute_receive {:grizzly, :report, %Report{command: %{name: :node_add_status}}}, 30
    assert Grizzly.inclusion_status() in [:node_add_stopping, :node_adding, :waiting_s2_keys]
    emit_cancelled(c, :inclusion_status)
    assert_receive {:grizzly, :report, %Report{command: %{name: :node_add_status}}}
    :sys.get_state(Grizzly.InclusionServer)
    assert Grizzly.inclusion_status() == :idle
  end

  test "provisioning delete-all and iteration preserve DSK and remaining count", %{controller: c} do
    assert {:ok, %Report{type: :ack_response}} = Grizzly.Network.delete_node_provisioning(nil)
    assert_receive {:native_call, :delete_provision, [<<>>]}
    task = Task.async(fn -> Grizzly.Network.list_node_provisionings(255) end)
    assert_receive {:native_call, :iter_get_provision, [seq, 255]}

    API.emit(c, :provision_iter_report, %{
      seq_no: seq,
      remaining: 0,
      dsk: <<1::128>>,
      dsk_length: 16
    })

    assert {:ok, %Report{command: %{name: :node_provisioning_list_iteration_report} = command}} =
             Task.await(task)

    assert Command.param!(command, :remaining_count) == 0
    assert Command.param!(command, :meta_extensions) == []
  end

  test "ZIPGateway helpers and nondefault native options fail explicitly" do
    assert {:error, :unsupported_backend_operation} = Grizzly.start_zipgateway()
    assert {:error, :unsupported_backend_operation} = Grizzly.restart_zipgateway()
    assert {:error, :unsupported_backend_operation} = Grizzly.stop_zipgateway()
    assert nil == Grizzly.listening_mode(2)
    refute Grizzly.zipgateway_ready?()

    assert {:error, :unsupported_backend_operation} =
             Grizzly.send_command(2, :node_list_get, seq_number: 1)

    assert {:error, :unsupported_backend_operation} =
             Grizzly.Inclusions.add_node(controller_id: 2)

    assert {:error, :unsupported_backend_option} = Grizzly.Inclusions.add_node(tx_opt: :low_power)

    assert_raise ArgumentError, fn ->
      Grizzly.Options.new(backend: :zwrap, zwave_firmware: %{enabled: true})
    end
  end

  test "closing a request session releases pending synchronous waiters" do
    task = Task.async(fn -> Grizzly.send_command(2, :switch_binary_get) end)
    assert_receive {:native_call, :mailbox_submit, _}
    Grizzly.Connection.close(2)
    assert {:error, :backend_down} = Task.await(task)
  end

  test "all rejected local commands are explicitly named in the unsupported inventory" do
    supported = [
      :node_add,
      :node_remove,
      :node_add_keys_set,
      :node_add_dsk_set,
      :default_set,
      :failed_node_remove,
      :node_provisioning_set,
      :node_provisioning_delete,
      :node_provisioning_get,
      :node_provisioning_list_iteration_get
    ]

    inventory = File.read!(Path.expand("../docs/zwrap-unsupported.md", __DIR__))

    for {name, spec} <- Commands.builtin_commands(),
        Management.local?(%{command_class: spec.command_class}),
        name not in supported do
      assert inventory =~ "`#{name}`", "missing unsupported operation #{name}"
    end
  end

  test "malformed/unknown incoming frames cannot terminate the controller", %{controller: c} do
    frame(c, 2, <<0x25, 3>>)
    frame(c, 2, <<0xFF, 0xFE>>)
    frame(c, 2, <<>>)
    assert Backend.ready?()
  end

  test "Multi Command routes children to requests, sessions and unsolicited handlers",
       %{controller: c} do
    {:ok, conn} =
      Grizzly.Connection.open(2,
        mode: :async,
        unnamed: true,
        session_commands: [:firmware_update_md_get]
      )

    Grizzly.subscribe(:battery_report)
    Grizzly.subscribe(:wake_up_notification)
    task = Task.async(fn -> Grizzly.send_command(2, :battery_get) end)
    assert_receive {:native_call, :mailbox_submit, [2, <<0x80, 2>>, _, _]}
    firmware = Commands.create!(:firmware_update_md_get, number_of_reports: 1, report_number: 1)
    payload = multi([<<0x84, 7>>, <<0x80, 3, 51>>, Grizzly.ZWave.to_binary(firmware)])
    frame(c, 2, payload)
    assert {:ok, %Report{command: %{name: :battery_report}}} = Task.await(task)
    assert_receive {:grizzly, :report, %Report{command: %{name: :wake_up_notification}}}

    assert_receive {:grizzly, :report,
                    %Report{command: %{name: :firmware_update_md_get}, command_ref: nil}}

    refute_receive {:grizzly, :report,
                    %Report{type: :unsolicited, command: %{name: :battery_report}}}

    GenServer.stop(conn)
  end

  test "empty aggregate fragments are consumed even when handler state does not change", %{
    controller: c
  } do
    Grizzly.subscribe(:association_report)
    task = Task.async(fn -> Grizzly.send_command(2, :association_get, grouping_identifier: 1) end)
    assert_receive {:native_call, :mailbox_submit, [2, <<0x85, 2, 1>>, _, _]}
    frame(c, 2, multi([<<0x85, 3, 1, 5, 1>>]))
    drain_receive()
    refute_receive {:grizzly, :report, %Report{type: :unsolicited}}
    frame(c, 2, <<0x85, 3, 1, 5, 0, 3>>)
    assert {:ok, %Report{command: command}} = Task.await(task)
    assert Command.param!(command, :nodes) == [3]
  end

  test "Supervision reports execution, not decoder or notification support", %{controller: c} do
    frame(c, 2, supervised(1, <<0x25, 1, 0xFF>>))
    assert_receive {:native_call, :send_data_appl_with_options, [2, <<0x6C, 2, 1, 0, 0>>, nil, _]}
    frame(c, 2, supervised(2, <<0x85, 1, 1, 3>>))

    assert_receive {:native_call, :send_data_appl_with_options,
                    [2, <<0x6C, 2, 2, 0xFF, 0>>, nil, _]}

    assert 3 in Grizzly.Associations.get(1).node_ids
    frame(c, 2, supervised(3, <<0x85, 1, 2, 4>>))
    assert_receive {:native_call, :send_data_appl_with_options, [2, <<0x6C, 2, 3, 2, 0>>, nil, _]}
    refute 4 in Grizzly.Associations.get(1).node_ids
    # GET under Supervision is unsupported, not executed with a fabricated success.
    frame(c, 2, supervised(4, <<0x85, 2, 1>>))
    assert_receive {:native_call, :send_data_appl_with_options, [2, <<0x6C, 2, 4, 0, 0>>, nil, _]}
    refute_receive {:native_call, :send_data_appl_with_options, [2, <<0x85, 3, _::binary>>, _, _]}
  end

  test "Supervision duplicates and multicast follow-up do not repeat mutations", %{controller: c} do
    payload = supervised(10, <<0x85, 4, 1, 3>>)
    assert :ok = Grizzly.Associations.save(1, [3])
    frame(c, 2, payload)

    assert_receive {:native_call, :send_data_appl_with_options,
                    [2, <<0x6C, 2, 10, 0xFF, 0>>, _, _]}

    assert :ok = Grizzly.Associations.save(1, [3])
    frame(c, 2, payload)
    drain_receive()
    assert 3 in Grizzly.Associations.get(1).node_ids
    refute_receive {:native_call, :send_data_appl_with_options, _}

    payload = supervised(11, <<0x85, 4, 1, 3>>)

    API.emit(c, :unsolicited_frame_received, %{
      node_id: 2,
      destination_node_id: 99,
      frame: payload,
      rx_flags: 4
    })

    drain_receive()
    refute 3 in Grizzly.Associations.get(1).node_ids
    refute_receive {:native_call, :send_data_appl_with_options, _}
    assert :ok = Grizzly.Associations.save(1, [3])
    frame(c, 2, payload)

    assert_receive {:native_call, :send_data_appl_with_options,
                    [2, <<0x6C, 2, 11, 0xFF, 0>>, _, _]}

    assert 3 in Grizzly.Associations.get(1).node_ids
    frame(c, 2, payload)
    drain_receive()
    refute_receive {:native_call, :send_data_appl_with_options, _}
  end

  test "authorization is applied to every normalized child and security level", %{controller: c} do
    Grizzly.subscribe(:native_event)
    # A real, decodable NM status must never reach the RF inclusion workflow.
    nm = Commands.create!(:node_remove_status, seq_number: 1, status: :done, node_id: 2)
    frame(c, 2, multi([Grizzly.ZWave.to_binary(nm)]))
    frame(c, 2, supervised(1, Grizzly.ZWave.to_binary(nm)))

    for scheme <- [255, 253, 7, 1] do
      API.emit(c, :unsolicited_frame_received, %{
        node_id: 2,
        frame: multi([supervised(2, <<0x85, 1, 1, 3>>)]),
        security_scheme: scheme,
        source_security_flags: 0x30,
        controller_security_flags: 0x70
      })
    end

    drain_receive()
    assert Grizzly.Associations.get(1) == nil
    refute_receive {:native_call, :send_data_appl_with_options, _}
    refute_receive {:grizzly, :report, %Report{command: %{name: :node_remove_status}}}

    API.emit(c, :unsolicited_frame_received, %{
      node_id: 310,
      source_endpoint: 12,
      frame: multi([supervised(3, <<0x85, 1, 1, 3>>)]),
      rx_flags: 2,
      security_scheme: 2,
      source_security_flags: 0x30,
      controller_security_flags: 0x70
    })

    assert_receive {:native_call, :send_data_appl_with_options,
                    [310, <<0x6C, 2, 3, 0xFF, 0>>, nil, opts]}

    assert opts == [
             security_scheme: 2,
             source_endpoint: 0,
             destination_endpoint: 12,
             low_power: true
           ]

    assert 3 in Grizzly.Associations.get(1).node_ids
  end

  test "invalid and absent context cannot be silently upgraded to root singlecast", %{
    controller: c
  } do
    Grizzly.subscribe(:native_event)

    send(
      Backend,
      {:zwrap, :unsolicited_frame_received,
       %{node_id: 2, frame: supervised(1, <<0x85, 1, 1, 3>>)}}
    )

    for invalid <- [
          %{destination_node_id: 7},
          %{destination_endpoint: 1},
          %{source_endpoint: 128},
          %{rx_flags: 0x40},
          %{security_scheme: 254}
        ] do
      API.emit(
        c,
        :unsolicited_frame_received,
        Map.merge(%{node_id: 2, frame: supervised(2, <<0x85, 1, 1, 3>>)}, invalid)
      )
    end

    drain_receive()
    assert Grizzly.Associations.get(1) == nil
    assert_receive {:grizzly, :native_event, %{event: :receive_dropped}}
    refute_receive {:native_call, :send_data_appl_with_options, _}
  end

  test "malformed Multi Command containers execute no partial children", %{controller: c} do
    command = <<0x85, 1, 1, 3>>

    for invalid <- [
          <<0x8F, 1, 2, 4, command::binary>>,
          <<0x8F, 1, 1, 4, command::binary, 0>>,
          <<0x8F, 1, 1, 255, command::binary>>,
          <<0x8F, 1, 0>>
        ] do
      frame(c, 2, invalid)
    end

    drain_receive()
    assert Grizzly.Associations.get(1) == nil
  end

  test "normalization bounds count, length and nesting before recursive public decoders" do
    alias Grizzly.Backends.Zwrap.Receiver

    assert {:ok, [{:command, <<0x80, 3, 50>>}]} = Receiver.normalize(multi([<<0x80, 3, 50>>]))
    frame = Enum.reduce(1..6, <<0x80, 3, 50>>, fn _, frame -> multi([frame]) end)
    assert {:error, :nesting} = Receiver.normalize(frame)

    assert {:error, :too_many_commands} =
             Receiver.normalize(multi(List.duplicate(<<0x84, 7>>, 65)))

    assert {:error, _} = Receiver.normalize(<<0x6C, 1, 1, 2, 0x80, 3, 0>>)
    assert {:error, _} = Receiver.normalize(<<0x6C, 1, 0x40, 2, 0x80, 3>>)
  end

  test "native Version does not advertise decoder-only command classes", %{controller: c} do
    frame(c, 2, <<0x86, 0x13, 0x25>>)

    assert_receive {:native_call, :send_data_appl_with_options,
                    [2, <<0x86, 0x14, 0x25, 0>>, _, _]}
  end

  test "native local Version and NIF queries agree with RF capability answers", %{controller: c} do
    assert {:ok, %Report{command: command}} =
             Grizzly.send_command(:gateway, :application_node_info_get)

    classes = Command.param!(command, :command_classes)
    assert :version in classes[:non_secure_supported]
    assert :manufacturer_specific in classes[:non_secure_supported]
    refute :association in classes[:non_secure_supported]

    assert {:ok, %Report{command: v}} =
             Grizzly.send_command(:gateway, :version_command_class_get,
               command_class: :association
             )

    assert Command.param!(v, :version) == 0
    assert {:ok, %Report{command: v}} = Grizzly.send_command(:gateway, :version_get)
    assert Grizzly.ZWave.to_binary(v) == <<0x86, 0x12, 7, 7, 18, 8, 0>>
    frame(c, 2, <<0x86, 0x11>>, 3)

    assert_receive {:native_call, :send_data_appl_with_options,
                    [2, <<0x86, 0x12, 7, 7, 18, 8, 0>>, nil, opts]}

    assert opts[:destination_endpoint] == 3
    frame(c, 2, <<0x86, 0x13, 0xEE>>)

    assert_receive {:native_call, :send_data_appl_with_options,
                    [2, <<0x86, 0x14, 0xEE, 0>>, nil, _]}

    frame(c, 2, <<0x72, 4>>)

    assert_receive {:native_call, :send_data_appl_with_options,
                    [2, <<0x72, 5, 271::16, 1::16, 2::16>>, nil, _]}

    assert {:ok, %Report{command: m}} = Grizzly.send_command(:gateway, :manufacturer_specific_get)
    assert Command.param!(m, :manufacturer_id) == 271
    refute_receive {:native_call, :mailbox_submit, _}
  end

  test "effective secure capability lists are not advertised at weaker schemes", %{controller: c} do
    API.application_info(
      c,
      <<1, 3, 2, 7, 7, 7, 18, 8, 0, 271::16, 1::16, 2::16, 3, 0x55, 0x56, 0x9F, 2, 0x86, 0x72>>
    )

    assert {:ok, %Report{command: info}} =
             Grizzly.send_command(:gateway, :application_node_info_get)

    assert Command.param!(info, :command_classes)[:secure_supported] == [
             :version,
             :manufacturer_specific
           ]

    for scheme <- [255, 2] do
      API.emit(c, :unsolicited_frame_received, %{
        node_id: 2,
        frame: <<0x86, 0x11>>,
        security_scheme: scheme,
        source_security_flags: if(scheme == 2, do: 0x20, else: 0),
        controller_security_flags: 0x60
      })
    end

    drain_receive()
    refute_receive {:native_call, :send_data_appl_with_options, _}

    API.emit(c, :unsolicited_frame_received, %{
      node_id: 2,
      frame: <<0x86, 0x11>>,
      security_scheme: 3,
      source_security_flags: 0x40,
      controller_security_flags: 0x60
    })

    assert_receive {:native_call, :send_data_appl_with_options,
                    [2, <<0x86, 0x12, _::binary>>, nil, opts]}

    assert opts[:security_scheme] == 3
    API.application_info(c, <<1, 3, 2>>)

    assert {:error, :invalid_application_info} =
             Grizzly.send_command(:gateway, :application_node_info_get)

    assert Backend.ready?()
  end

  test "native association reports project endpoints and capacity without false lifeline claims",
       %{controller: c} do
    assert :ok = Grizzly.Associations.save(1, [{3, 2}])
    frame(c, 2, <<0x85, 2, 1>>)
    assert_receive {:native_call, :send_data_appl_with_options, [2, <<0x85, 3, 1, 1, 0>>, nil, _]}
    frame(c, 2, <<0x8E, 2, 1>>)

    assert_receive {:native_call, :send_data_appl_with_options,
                    [2, <<0x8E, 3, 1, 1, 0, 0, 3, 2>>, nil, _]}

    frame(c, 2, <<0x59, 5, 0, 1>>)
    assert_receive {:native_call, :send_data_appl_with_options, [2, <<0x59, 6, 1, 0>>, nil, _]}
  end

  test "native association report capacity and fragments reflect the actual stored group", %{
    controller: c
  } do
    :sys.replace_state(Grizzly.Associations, &%{&1 | max_per_group: 130})
    assert :ok = Grizzly.Associations.save_exact(1, Enum.map(1..65, &{&1, 1}))
    frame(c, 2, <<0x8E, 2, 1>>)

    assert_receive {:native_call, :send_data_appl_with_options,
                    [2, <<0x8E, 3, 1, 130, 1, 0, entries::binary>>, nil, _]}

    assert byte_size(entries) == 128

    assert_receive {:native_call, :send_data_appl_with_options,
                    [2, <<0x8E, 3, 1, 130, 0, 0, 65, 1>>, nil, _]}
  end

  test "invalid or over-capacity native association mutations do not partially write", %{
    controller: c
  } do
    for {cmd, id} <-
          Enum.with_index(
            [
              <<0x85, 1, 1, 3, 4>>,
              <<0x85, 1, 1, 233>>,
              <<0x8E, 1, 1, 0, 3, 0x81>>,
              <<0x8E, 4>>,
              <<0x8E, 1, 1, 3, 0, 4>>
            ],
            1
          ) do
      frame(c, 2, supervised(id, cmd))

      assert_receive {:native_call, :send_data_appl_with_options,
                      [2, <<0x6C, 2, ^id, status, 0>>, nil, _]}

      assert status in [0, 2]
      assert Grizzly.Associations.get(1) == nil
    end
  end

  test "admission is bounded without blocking the backend mailbox", %{controller: c} do
    receiver = Process.whereis(Grizzly.Backends.Zwrap.Receiver)
    Grizzly.subscribe(:native_event)
    :sys.suspend(receiver)
    on_exit(fn -> if Process.alive?(receiver), do: :sys.resume(receiver) end)
    for _ <- 1..130, do: frame(c, 2, <<0x80, 3, 50>>)
    assert MapSet.size(:sys.get_state(Backend).receive_pending) == 128
    assert Backend.ready?()
    assert_receive {:grizzly, :native_event, %{event: :receive_dropped, reason: :busy}}
    :sys.resume(receiver)
    drain_receive()
    assert MapSet.size(:sys.get_state(Backend).receive_pending) == 0
  end

  test "full Supervision history fails closed instead of evicting an executed peer", %{
    controller: c
  } do
    frame(c, 2, supervised(1, <<0x85, 1, 1, 3>>))
    assert_receive {:native_call, :send_data_appl_with_options, _}

    :sys.replace_state(Grizzly.Backends.Zwrap.Receiver, fn state ->
      %{state | sessions: Enum.reduce(1..1023, state.sessions, &Map.put(&2, &1, %{}))}
    end)

    Grizzly.subscribe(:native_event)
    frame(c, 3, supervised(1, <<0x85, 4, 1, 3>>))
    drain_receive()
    assert 3 in Grizzly.Associations.get(1).node_ids

    assert_receive {:grizzly, :native_event,
                    %{event: :receive_dropped, reason: :supervision_capacity}}

    frame(c, 2, supervised(2, <<0x85, 4, 1, 3>>))

    assert_receive {:native_call, :send_data_appl_with_options,
                    [2, <<0x6C, 2, 2, 0xFF, 0>>, _, _]}

    refute 3 in Grizzly.Associations.get(1).node_ids
  end

  defmodule UncorrelatedHandler do
    @behaviour Grizzly.Requests.Handler

    def init(_, _), do: {:ok, nil}
    def handle_ack(state), do: {:continue, state}
    def handle_command(_, state), do: {:continue, state}
  end

  test "custom native request handlers must supply explicit correlation" do
    assert {:error, :unsupported_native_matcher} =
             Grizzly.send_command(2, :battery_get, [], handler: {UncorrelatedHandler, []})

    refute_receive {:native_call, :mailbox_submit, _}
  end

  test "ordinary async connections do not request a native lease; sessions renew and release", %{
    controller: c
  } do
    {:ok, ordinary} = Grizzly.Connection.open(2, mode: :async, unnamed: true)
    refute_receive {:native_call, :mailbox_hold, _}
    GenServer.stop(ordinary)

    {:ok, session} =
      Grizzly.Connection.open(2, mode: :async, unnamed: true, session_commands: [:battery_report])

    assert_receive {:native_call, :mailbox_hold, [2, 0]}
    lease = :sys.get_state(Backend).sessions[session].lease
    frame(c, 2, <<0x80, 3, 50>>)
    assert_receive {:grizzly, :report, %Report{command: %{name: :battery_report}}}
    assert_receive {:native_call, :mailbox_hold, [2, ^lease]}
    GenServer.stop(session)
    assert_receive {:native_call, :mailbox_release_lease, [^lease]}
    assert :sys.get_state(Backend).sessions == %{}
  end

  test "queue acceptance cannot consume a report before native transport admission", %{
    controller: c
  } do
    API.defer_admission(c)
    task = Task.async(fn -> Grizzly.send_command(2, :battery_get, [], timeout: 2_000) end)
    assert_receive {:native_call, :mailbox_submit, [2, _, context, _]}
    frame(c, 2, <<0x80, 3, 50>>)
    drain_receive()
    assert Task.yield(task, 20) == nil
    API.emit(c, :mailbox_admitted, %{context: context})
    frame(c, 2, <<0x80, 3, 51>>)
    assert {:ok, %Report{command: %{name: :battery_report}}} = Task.await(task)
  end

  test "the native helper is the only mailbox owner" do
    refute Process.whereis(Grizzly.Backends.Zwrap.Mailbox)
    assert Backend.ready?()
  end

  test "provisioning get and iteration retain LR identity and unknown metadata", %{controller: c} do
    dsk = DSK.new(<<310::128>>)
    vendor = <<0xFC, 100, :binary.copy(<<0x55>>, 100)::binary>>
    tlv = <<0x6E, 4, 0, 1, 310::16>> <> vendor

    for kind <- [:get, :iterate] do
      task =
        Task.async(fn ->
          if kind == :get,
            do: Grizzly.Network.get_node_provisioning(dsk),
            else: Grizzly.Network.list_node_provisionings(255)
        end)

      {event, fields} =
        if kind == :get do
          assert_receive {:native_call, :get_provision, [_]}
          {:provision_report, %{}}
        else
          assert_receive {:native_call, :iter_get_provision, [seq, 255]}
          {:provision_iter_report, %{seq_no: seq, remaining: 0}}
        end

      API.emit(c, event, Map.merge(fields, %{dsk: dsk.raw, dsk_length: 16, tlv: tlv}))
      assert {:ok, %Report{command: command}} = Task.await(task)

      assert Command.param!(command, :meta_extensions) == [
               network_status: {310, :included},
               unknown: vendor
             ]
    end
  end

  test "malformed terminal provisioning metadata is an error, not a backend crash or stuck query",
       %{controller: c} do
    Grizzly.subscribe(:native_event)
    backend = Process.whereis(Backend)
    dsk = DSK.new(<<310::128>>)

    for kind <- [:get, :iterate] do
      task =
        Task.async(fn ->
          if kind == :get,
            do: Grizzly.Network.get_node_provisioning(dsk),
            else: Grizzly.Network.list_node_provisionings(255)
        end)

      {event, fields} =
        if kind == :get do
          assert_receive {:native_call, :get_provision, [_]}
          {:provision_report, %{}}
        else
          assert_receive {:native_call, :iter_get_provision, [seq, 255]}
          {:provision_iter_report, %{seq_no: seq, remaining: 0}}
        end

      API.emit(c, event, Map.merge(fields, %{dsk: dsk.raw, tlv: <<0x6E, 4, 0, 1, 1>>}))
      assert {:error, :invalid_provisioning_metadata} = Task.await(task)

      assert_receive {:grizzly, :native_event,
                      %{event: :native_error, fields: %{reason: :invalid_provisioning_metadata}}}

      assert Process.whereis(Backend) == backend
      assert :sys.get_state(Backend).operations == %{}
    end

    task = Task.async(fn -> Grizzly.Network.get_node_provisioning(dsk) end)
    assert_receive {:native_call, :get_provision, [_]}
    API.emit(c, :provision_report, %{dsk: dsk.raw, tlv: <<0x6E, 4, 0, 1, 310::16>>})
    assert {:ok, %Report{command: command}} = Task.await(task)
    assert Command.param!(command, :meta_extensions) == [network_status: {310, :included}]
  end

  defp emit_cancelled(c, :inclusion_status) do
    API.emit(c, :inclusion_status, %{
      result: :error,
      status: :failed,
      node_id: 0,
      cancelled: true,
      properties1: 0,
      properties2: 0,
      basic_device_class: 0,
      generic_device_class: 0,
      specific_device_class: 0,
      command_class_bytes: []
    })
  end

  defp emit_cancelled(c, :node_remove_status),
    do: API.emit(c, :node_remove_status, %{result: :error, node_id: 0, cancelled: true})

  defp await_inventory_retired(remaining \\ 100)
  defp await_inventory_retired(0), do: flunk("inventory operation did not retire")

  defp await_inventory_retired(remaining) do
    if :sys.get_state(Backend).operations == %{} do
      :ok
    else
      Process.sleep(10)
      await_inventory_retired(remaining - 1)
    end
  end

  defp supervised(id, bytes), do: <<0x6C, 1, id, byte_size(bytes), bytes::binary>>

  defp multi(frames),
    do:
      <<0x8F, 1, length(frames)>> <>
        Enum.map_join(frames, fn frame -> <<byte_size(frame), frame::binary>> end)

  defp drain_receive() do
    :sys.get_state(Backend)
    :sys.get_state(Grizzly.Backends.Zwrap.Receiver)
    :sys.get_state(Backend)
  end

  defp frame(controller, node_id, frame, endpoint \\ 0) do
    API.emit(controller, :unsolicited_frame_received, %{
      node_id: node_id,
      frame: frame,
      source_endpoint: endpoint,
      destination_endpoint: 0
    })
  end

  test "more_info is compatible with the native mailbox idle grace", %{controller: c} do
    task =
      Task.async(fn ->
        Grizzly.send_command(2, :switch_binary_set, [target_value: :on], more_info: true)
      end)

    assert_receive {:native_call, :mailbox_submit, [2, _, context, _]}
    API.emit(c, :send_data_appl_complete, %{context: context, status: :ok})
    assert {:ok, %Report{type: :ack_response}} = Task.await(task)
  end

  test "unmatched firmware requests reach only an opted-in async session", %{controller: c} do
    {:ok, conn} =
      Grizzly.Connection.open(2,
        mode: :async,
        unnamed: true,
        session_commands: [:firmware_update_md_get]
      )

    command = Commands.create!(:firmware_update_md_get, number_of_reports: 1, report_number: 1)

    API.emit(c, :unsolicited_frame_received, %{
      node_id: 2,
      frame: Grizzly.ZWave.to_binary(command)
    })

    assert_receive {:grizzly, :report,
                    %Report{command: %{name: :firmware_update_md_get}, command_ref: nil}}

    refute_receive {:grizzly, :report, %Report{command: %{name: :firmware_update_md_get}}}
    GenServer.stop(conn)
  end

  test "native Home ID and key inspection do not depend on log scraping", %{controller: c} do
    assert Grizzly.home_id() == "01020304"
    assert Grizzly.network_keys() == []
    assert Grizzly.zniffer_network_keys() == nil

    keys = %{
      assigned_key_mask: 0x9F,
      s0: <<1::128>>,
      s2_unauthenticated: <<2::128>>,
      s2_authenticated: <<3::128>>,
      s2_access: <<4::128>>,
      s2_authenticated_lr: <<5::128>>,
      s2_access_lr: <<6::128>>
    }

    API.keys(c, keys)
    Grizzly.subscribe(:native_event)
    exported = Grizzly.network_keys()
    assert exported[:s0] == Base.encode16(<<1::128>>)
    assert exported[:s2_access_control_long_range] == Base.encode16(<<6::128>>)
    assert length(exported) == 6
    text = Grizzly.zniffer_network_keys()
    assert text =~ "01020304.txt:"
    assert text =~ "9F;#{Base.encode16(<<6::128>>)};1"
    refute_receive {:grizzly, :native_event, _}
    API.keys(c, %{keys | assigned_key_mask: 0x80})
    assert Grizzly.network_keys() == [s0: Base.encode16(<<1::128>>)]
    assert Grizzly.zniffer_network_keys() == nil
  end

  test "top-level native settings are normalized and forwarded without nil shadowing" do
    assert_receive {:zwrap_started, _}
    Supervisor.stop(Grizzly.Supervisor)

    opts =
      Keyword.merge(GrizzlyTest.Utils.default_options_args(),
        rf_region: :us,
        power_level: {-5, 6},
        manufacturer_id: 0x1234,
        product_type: 0x4321,
        product_id: 0xABCD,
        hardware_version: 9,
        zwrap_options: [api: API, owner: self(), rf_region: nil]
      )

    {:ok, supervisor} = Grizzly.Supervisor.start_link(opts)
    Process.unlink(supervisor)
    assert_receive {:zwrap_started, settings}
    assert settings[:rf_region] == 1
    assert settings[:power_level] == {-5, 6}
    assert settings[:manufacturer_id] == 0x1234
    assert settings[:product_type] == 0x4321
    assert settings[:product_id] == 0xABCD
    assert settings[:hardware_version] == 9
  end

  test "conflicting nested settings fail before the native controller starts" do
    assert_receive {:zwrap_started, _}
    Supervisor.stop(Grizzly.Supervisor)

    opts =
      Keyword.merge(GrizzlyTest.Utils.default_options_args(),
        rf_region: :us,
        zwrap_options: [api: API, owner: self(), rf_region: :eu]
      )

    task =
      Task.async(fn ->
        Process.flag(:trap_exit, true)
        Grizzly.Supervisor.start_link(opts)
      end)

    assert {:error, reason} = Task.await(task)
    assert inspect(reason) =~ "conflicting Grizzly/Zwrap initialization setting"
    refute_receive {:zwrap_started, _}
  end
end
