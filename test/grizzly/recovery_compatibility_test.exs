defmodule Grizzly.RecoveryCompatibilityTest do
  use ExUnit.Case, async: false
  use Mimic.DSL

  alias Grizzly.Report
  alias Grizzly.ZWave

  setup :verify_on_exit!
  setup :set_mimic_private

  test "legacy cached descriptions retain the actual wire facts without inferred grants" do
    # Legacy cache response: not responding, but a description is present.
    assert {:ok, command} = ZWave.from_binary(<<0x52, 4, 7, 0x15, 0x80, 0x80, 0, 4, 16, 1, 0x25>>)
    report = Report.command(:gateway, command)

    expect Grizzly.send_command(:gateway, :node_info_cached_get, params, _opts) do
      assert params[:max_age] == :infinity
      {:ok, report}
    end

    assert {:ok, ^report} = Grizzly.Node.get_description(219)
    assert command.params[:status] == :not_responding
    refute Keyword.has_key?(command.params, :granted_keys)
    refute Keyword.has_key?(command.params, :security_state)
    refute Keyword.has_key?(command.params, :interview_complete?)
    Grizzly.Storage.delete_matches(["node", "219"])
  end

  test "fresh recovery membership distinguishes outdated legacy reports" do
    for {status, result} <- [latest: {:ok, [1, 2]}, outdated: {:error, :inventory_outdated}] do
      command =
        Grizzly.create_command!(:node_list_report,
          seq_number: 1,
          controller_id: 1,
          status: status,
          node_ids: [1, 2]
        )

      assert {:ok, wire_command} = ZWave.from_binary(ZWave.to_binary(command))

      expect Grizzly.send_command(:gateway, :node_list_get, _params, _opts),
        do: {:ok, Report.command(:gateway, wire_command)}

      assert result == Grizzly.Network.current_members(1, [])
    end
  end
end
