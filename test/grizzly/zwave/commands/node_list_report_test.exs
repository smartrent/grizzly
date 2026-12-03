defmodule Grizzly.ZWave.Commands.NodeListReportTest do
  use ExUnit.Case, async: true

  alias Grizzly.ZWave.Commands
  alias Grizzly.ZWave.Commands.NodeListReport

  test "classic reports retain their original wire size" do
    params = [seq_number: 9, controller_id: 7, status: :latest, node_ids: [2, 7, 232]]
    command = Commands.create!(:node_list_report, params)
    encoded = NodeListReport.encode_params(nil, command)
    assert byte_size(encoded) == 32
    assert {:ok, decoded} = NodeListReport.decode_params(nil, encoded)
    assert Map.new(decoded) == Map.new(params)
  end

  test "LR membership survives encoding without truncating the classic mask" do
    ids = [2, 7, 232, 256, 263, 264, 1279, 1280, 4000]
    params = [seq_number: 9, controller_id: 7, status: :outdated, node_ids: ids]
    command = Commands.create!(:node_list_report, params)
    encoded = NodeListReport.encode_params(nil, command)
    assert byte_size(encoded) == 32 + 2 + 469
    assert {:ok, decoded} = NodeListReport.decode_params(nil, encoded)
    assert Map.new(decoded) == Map.new(params)
  end

  test "unrepresentable controller IDs are not silently truncated" do
    command =
      Commands.create!(:node_list_report,
        seq_number: 9,
        controller_id: 310,
        status: :latest,
        node_ids: [310]
      )

    assert_raise ArgumentError, fn -> NodeListReport.encode_params(nil, command) end
  end
end
