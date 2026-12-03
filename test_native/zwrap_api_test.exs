defmodule GrizzlyTest.ZwrapAPITest do
  use ExUnit.Case, async: false

  alias GrizzlyTest.ZwrapAPI, as: API

  test "a scripted management start publishes acceptance before exposing the start to the driver" do
    {:ok, controller} = API.start_link(owner: self())
    assert_receive {:zwrap_started, _}
    :ok = API.subscribe(controller)

    assert {:ok, id} = API.management_start(controller, :remove_failed_node, node_id: 2)

    # Receive the next message, rather than selectively matching acceptance.
    # The driver may immediately issue a terminal event on observing native_call.
    assert_receive first
    assert {:zwrap, :management_event, %{active: true, operation_id: ^id}} = first
    assert_receive {:native_call, :remove_failed_node, [2]}

    API.emit(controller, :failed_node_remove_status, %{node_id: 2, result: :success})
    assert_receive {:zwrap, :failed_node_remove_status, %{operation_id: ^id}}
    assert_receive {:zwrap, :management_event, %{active: false, operation_id: ^id}}
  end
end
