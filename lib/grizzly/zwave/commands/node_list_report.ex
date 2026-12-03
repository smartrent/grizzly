defmodule Grizzly.ZWave.Commands.NodeListReport do
  @moduledoc """
  The NODE_LIST_REPORT command
  """

  @behaviour Grizzly.ZWave.Command

  alias Grizzly.ZWave.Command
  alias Grizzly.ZWave.DecodeError
  alias Grizzly.ZWave.NodeIdList

  @impl Grizzly.ZWave.Command
  def encode_params(_spec, command) do
    seq_number = Command.param!(command, :seq_number)
    node_ids = encode_node_ids(Command.param!(command, :node_ids))
    status = encode_status(Command.param!(command, :status))
    controller_id = encode_controller_id(Command.param!(command, :controller_id))

    <<seq_number, status, controller_id>> <> node_ids
  end

  @impl Grizzly.ZWave.Command
  def decode_params(_spec, <<seq_number, status, controller_id, node_ids::binary>>) do
    case decode_status(status) do
      {:ok, status} ->
        controller_id = decode_controller_id(controller_id)
        node_ids = NodeIdList.parse(node_ids)

        {:ok,
         [
           seq_number: seq_number,
           controller_id: controller_id,
           status: status,
           node_ids: node_ids
         ]}

      {:error, %DecodeError{}} = error ->
        error
    end
  end

  defp encode_node_ids(node_ids) do
    unless Enum.all?(node_ids, &(&1 in 1..232 or &1 in 256..4000)) do
      raise ArgumentError, "invalid network node ID"
    end

    # Preserve the original classic-only layout, but never truncate LR IDs.
    NodeIdList.to_binary(node_ids, extended: Enum.any?(node_ids, &(&1 >= 256)))
  end

  defp encode_status(:latest), do: 0x00
  defp encode_status(:outdated), do: 0x01

  defp decode_status(0x00), do: {:ok, :latest}
  defp decode_status(0x01), do: {:ok, :outdated}

  defp decode_status(byte),
    do: {:error, %DecodeError{value: byte, param: :status, command: :node_list_report}}

  defp encode_controller_id(:unknown), do: 0x00
  defp encode_controller_id(byte) when byte in 0..232, do: byte

  defp encode_controller_id(_),
    do: raise(ArgumentError, "controller ID has no classic wire representation")

  defp decode_controller_id(0x00), do: :unknown
  defp decode_controller_id(controller_id), do: controller_id
end
