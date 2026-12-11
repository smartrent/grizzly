defmodule Grizzly.NativeVirtualDevicesTest do
  use ExUnit.Case, async: false

  alias Grizzly.VirtualDevices
  alias Grizzly.VirtualDevices.Thermostat

  defmodule Handler do
    def handle_report(_report, opts) do
      if opts[:fail], do: raise("application not started")
      :ok
    end
  end

  test "failed registration notification does not leave an orphaned virtual device" do
    id = {:virtual, 42}
    :ok = Grizzly.subscribe(:virtual_device_registered)

    assert_raise RuntimeError, "application not started", fn ->
      VirtualDevices.add_device!(id, Thermostat, inclusion_handler: {Handler, fail: true})
    end

    refute id in VirtualDevices.list_nodes()
    refute_receive {:grizzly, :virtual_device_registered, ^id}
    assert {:ok, ^id} = VirtualDevices.add_device(id, Thermostat, inclusion_handler: Handler)
    assert_receive {:grizzly, :virtual_device_registered, ^id}
    assert id in VirtualDevices.list_nodes()
    assert {:ok, %Grizzly.Report{command: %{params: params}}} = Grizzly.Node.get_info(id)
    assert params[:status] == :ok
    assert :ok = VirtualDevices.remove_device(id, inclusion_handler: Handler)
  end
end
