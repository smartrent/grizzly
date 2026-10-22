defmodule Grizzly.ZWave.SmartStart.MetaExtensionTest do
  use ExUnit.Case, async: true

  alias Grizzly.ZWave.Security
  alias Grizzly.ZWave.SmartStart.MetaExtension

  describe "advanced joining" do
    test "encode all keys" do
      assert <<0x6B, 0x01, 0x47>> ==
               MetaExtension.encode({:advanced_joining, Security.keys()})
    end

    test "invalid security keys are ignored" do
      assert <<0x6B, 0x01, 0x02>> ==
               MetaExtension.encode({:advanced_joining, [:red, :s2_authenticated]})
    end
  end

  describe "bootstrapping mode" do
    test "encodes security_2 mode" do
      assert <<0x6D, 0x01, 0x00>> == MetaExtension.encode({:bootstrapping_mode, :security_2})
    end

    test "encodes smart_start mode" do
      assert <<0x6D, 0x01, 0x01>> == MetaExtension.encode({:bootstrapping_mode, :smart_start})
    end

    test "encodes long_range mode" do
      assert <<0x6D, 0x01, 0x02>> == MetaExtension.encode({:bootstrapping_mode, :long_range})
    end

    test "parses security 2" do
      assert [bootstrapping_mode: :security_2] == MetaExtension.parse(<<0x6D, 0x01, 0x00>>)
    end

    test "parses smart start" do
      assert [bootstrapping_mode: :smart_start] == MetaExtension.parse(<<0x6D, 0x01, 0x01>>)
    end

    test "parses long range" do
      assert [bootstrapping_mode: :long_range] == MetaExtension.parse(<<0x6D, 0x01, 0x02>>)
    end
  end

  describe "location information" do
    test "encodes" do
      expected_bin = <<0x66, 0x0D, 108, 111, 99, 97, 116, 105, 111, 110, 49, 50, 51, 52, 48>>

      assert expected_bin == MetaExtension.encode({:location_information, "location12340"})
    end

    test "parses" do
      bin = <<0x66, 0x0D, 108, 111, 99, 97, 116, 105, 111, 110, 49, 50, 51, 52, 48>>

      assert [location_information: "location12340"] == MetaExtension.parse(bin)
    end
  end

  describe "max interval request" do
    test "encodes" do
      expected_binary = <<0x04, 0x01, 0x4C>>

      assert expected_binary == MetaExtension.encode({:max_inclusion_request_interval, 10368})
    end

    test "parses" do
      binary = <<0x04, 0x01, 0x54>>

      assert [max_inclusion_request_interval: 10752] == MetaExtension.parse(binary)
    end
  end

  describe "name information" do
    test "encodes with dot" do
      expected_bin = <<100, 12, 104, 101, 108, 108, 111, 92, 46, 119, 111, 114, 108, 100>>

      assert expected_bin == MetaExtension.encode({:name_information, "hello.world"})
    end

    test "parses" do
      bin = <<0x64, 0x0E, 109, 121, 32, 90, 45, 87, 97, 118, 101, 32, 110, 111, 100, 101>>

      assert [name_information: "my Z-Wave node"] == MetaExtension.parse(bin)
    end
  end

  describe "network status" do
    test "encodes when status is :not_in_network" do
      expected_binary = <<0x6E, 0x02, 0x01, 0x00>>

      assert expected_binary == MetaExtension.encode({:network_status, {1, :not_in_network}})
    end

    test "encodes when status is :included" do
      expected_binary = <<0x6E, 0x02, 0x01, 0x01>>

      assert expected_binary == MetaExtension.encode({:network_status, {1, :included}})
    end

    test "encodes when status is :failing" do
      expected_binary = <<0x6E, 0x02, 0x01, 0x02>>

      assert expected_binary == MetaExtension.encode({:network_status, {1, :failing}})
    end

    test "parses when status is :not_in_network - LR enabled" do
      binary = <<0x6E, 0x04, 0x01, 0x00, 0x00, 0x0A>>

      assert [network_status: {1, :not_in_network}] == MetaExtension.parse(binary)
    end

    test "parses when status is :not_in_network - LR NOT enabled" do
      binary = <<0x6E, 0x02, 0x01, 0x00>>

      assert [network_status: {1, :not_in_network}] == MetaExtension.parse(binary)
    end

    test "parses when status is :included - LR enabled" do
      binary = <<0x6E, 0x04, 0x01, 0x01, 0x00, 0x0A>>

      assert [network_status: {1, :included}] == MetaExtension.parse(binary)
    end

    test "parses when status is :included - LR NOT enabled" do
      binary = <<0x6E, 0x02, 0x01, 0x01>>

      assert [network_status: {1, :included}] == MetaExtension.parse(binary)
    end

    test "parses when status is :failing - LR enabled" do
      binary = <<0x6E, 0x04, 0x01, 0x02, 0x00, 0x0A>>

      assert [network_status: {1, :failing}] == MetaExtension.parse(binary)
    end

    test "parses when status is :failing - LR NOT enabled" do
      binary = <<0x6E, 0x02, 0x01, 0x02>>

      assert [network_status: {1, :failing}] == MetaExtension.parse(binary)
    end
  end

  describe "Network Status LR identity" do
    test "uses the LR field when the classic field is zero" do
      for node <- [256, 310, 4000],
          {byte, status} <- [{0, :not_in_network}, {1, :included}, {2, :failing}] do
        assert [network_status: {^node, ^status}] =
                 MetaExtension.parse(<<0x6E, 4, 0, byte, node::16>>)
      end
    end

    test "encodes LR without narrowing and round trips its semantic identity" do
      for node <- [256, 310, 4000] do
        assert <<0x6E, 4, 0, 1, node::16>> ==
                 MetaExtension.encode({:network_status, {node, :included}})

        assert [network_status: {^node, :included}] =
                 MetaExtension.parse(MetaExtension.encode({:network_status, {node, :included}}))
      end
    end
  end

  describe "Network Status validation and composition" do
    test "unassigned and classic IDs retain both supported layouts" do
      for node <- [0, 1, 232] do
        assert [network_status: {^node, :included}] = MetaExtension.parse(<<0x6E, 2, node, 1>>)

        assert [network_status: {^node, :included}] =
                 MetaExtension.parse(<<0x6E, 4, node, 1, 0::16>>)
      end

      # Preserve the classic byte's established precedence over unused padding.
      assert [network_status: {7, :included}] = MetaExtension.parse(<<0x6E, 4, 7, 1, 310::16>>)
      assert <<0x6E, 2, 7, 1>> = MetaExtension.encode({:network_status, {7, :included}})
    end

    test "invalid Network Status values remain raw unknown TLVs, without consuming neighbors" do
      for tlv <- [
            <<0x6E, 0>>,
            <<0x6E, 1, 0>>,
            <<0x6E, 3, 0, 1, 1>>,
            <<0x6E, 5, 0, 1, 1, 2, 3>>,
            <<0x6E, 2, 7, 3>>,
            <<0x6E, 4, 0, 255, 310::16>>,
            <<0x6E, 2, 233, 1>>,
            <<0x6E, 2, 255, 1>>,
            <<0x6E, 4, 0, 1, 255::16>>,
            <<0x6E, 4, 0, 1, 4001::16>>,
            <<0x6E, 4, 0, 1, 65535::16>>,
            <<0x6F, 4, 0, 1, 310::16>>
          ] do
        assert [unknown: ^tlv, name_information: "LR"] =
                 MetaExtension.parse(tlv <> <<0x64, 2, "LR">>)
      end
    end

    test "truncated lengths cannot become a successful partial parse" do
      complete = <<0x6E, 4, 0, 1, 310::16>>

      for length <- 1..5 do
        assert_raise FunctionClauseError, fn ->
          MetaExtension.parse(binary_part(complete, 0, length))
        end
      end

      assert_raise FunctionClauseError, fn -> MetaExtension.parse(complete <> <<0xFC, 2, 1>>) end
    end

    test "reserved and out-of-range IDs cannot be encoded by narrowing" do
      for node <- [-1, 233, 255, 4001, 65536] do
        assert_raise FunctionClauseError, fn ->
          MetaExtension.encode({:network_status, {node, :included}})
        end
      end
    end

    test "mixed extensions preserve unknown bytes, identity, status and ordering" do
      vendor = <<0xFC, 100, :binary.copy(<<0x55>>, 100)::binary>>
      bytes = <<0x64, 2, "LR">> <> vendor <> <<0x6E, 4, 0, 2, 310::16, 0x6D, 1, 2>>
      extensions = MetaExtension.parse(bytes)

      assert [
               name_information: "LR",
               unknown: ^vendor,
               network_status: {310, :failing},
               bootstrapping_mode: :long_range
             ] = extensions

      assert bytes == Enum.map_join(extensions, &MetaExtension.encode/1)
    end

    test "both provisioning report codecs round trip a full LR identity" do
      alias Grizzly.ZWave
      alias Grizzly.ZWave.Command
      alias Grizzly.ZWave.Commands
      alias Grizzly.ZWave.DSK

      for name <- [:node_provisioning_report, :node_provisioning_list_iteration_report] do
        dsk = DSK.new(<<310::128>>)
        metadata = [network_status: {310, :included}, unknown: <<0xFC, 3, 1, 2, 3>>]
        params = [seq_number: 7, dsk: dsk, meta_extensions: metadata]

        params =
          if name == :node_provisioning_list_iteration_report,
            do: Keyword.put(params, :remaining_count, 0),
            else: params

        command = Commands.create!(name, params)
        assert {:ok, decoded} = ZWave.from_binary(ZWave.to_binary(command))
        assert Command.param!(decoded, :meta_extensions) == metadata
        assert Command.param!(decoded, :dsk) == dsk
      end
    end
  end

  describe "product id" do
    test "encodes" do
      expected_binary = <<0x02, 0x08, 0xFF, 0xFF, 0xEE, 0xEE, 0xAA, 0xAA, 0x01, 0x02>>
      extension_values = {0xFFFF, 0xEEEE, 0xAAAA, "1.2"}

      assert expected_binary == MetaExtension.encode({:product_id, extension_values})
    end

    test "parses" do
      binary = <<0x02, 0x08, 0x40, 0x01, 0x20, 0x00, 0x12, 0x34, 0x01, 0x02>>
      expected_values = {0x4001, 0x2000, 0x1234, "1.2"}

      assert [product_id: expected_values] == MetaExtension.parse(binary)
    end
  end

  describe "smart start inclusion setting" do
    test "encode pending setting" do
      expected_binary = <<0x69, 0x01, 0x00>>

      assert expected_binary == MetaExtension.encode({:smart_start_inclusion_setting, :pending})
    end

    test "encode passive setting" do
      expected_binary = <<0x69, 0x01, 0x02>>

      assert expected_binary == MetaExtension.encode({:smart_start_inclusion_setting, :passive})
    end

    test "encode ignored setting" do
      expected_binary = <<0x69, 0x01, 0x03>>

      assert expected_binary == MetaExtension.encode({:smart_start_inclusion_setting, :ignored})
    end

    test "parses pending setting" do
      binary = <<0x69, 0x01, 0x00>>

      assert [smart_start_inclusion_setting: :pending] == MetaExtension.parse(binary)
    end

    test "decodes passive setting" do
      binary = <<0x69, 0x01, 0x02>>

      assert [smart_start_inclusion_setting: :passive] == MetaExtension.parse(binary)
    end

    test "decodes ignored setting" do
      binary = <<0x69, 0x01, 0x03>>

      assert [smart_start_inclusion_setting: :ignored] == MetaExtension.parse(binary)
    end
  end

  describe "product type" do
    test "encodes" do
      expected_binary = <<0x00, 0x04, 0x20, 0x01, 0x0C, 0x00>>
      extension_values = {:sensor_binary, :routing_sensor_binary, :generic_sensor_notification}

      assert expected_binary == MetaExtension.encode({:product_type, extension_values})
    end

    test "parses" do
      binary = <<0x00, 0x04, 0x40, 0x01, 0x20, 0x00>>
      extension_values = {:entry_control, :door_lock, :generic_entry_control}

      assert [product_type: extension_values] == MetaExtension.parse(binary)
    end
  end

  describe "unknown extension" do
    test "encodes" do
      assert <<0xAA, 0x01, 0x04>> == MetaExtension.encode({:unknown, <<0xAA, 0x01, 0x04>>})
    end

    test "parses" do
      assert [unknown: <<0xAA, 0x02, 0x04, 0x04>>] ==
               MetaExtension.parse(<<0xAA, 0x02, 0x04, 0x04>>)
    end
  end
end
