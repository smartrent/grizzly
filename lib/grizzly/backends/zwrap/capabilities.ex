defmodule Grizzly.Backends.Zwrap.Capabilities do
  @moduledoc false

  alias Grizzly.ZWave.Command
  alias Grizzly.ZWave.CommandClasses
  alias Grizzly.ZWave.Commands

  # These versions describe the selected native transports and the fixed v1 host
  # profile, not every supported codec. A class must also be in the live PAN list.
  @versions %{0x56 => 1, 0x55 => 2, 0x98 => 1, 0x9F => 1, 0x86 => 1, 0x72 => 1}

  def query(%{api: api, controller: controller}) do
    with {:ok, bytes} <- api.control(controller, :application_info, []), do: decode(bytes)
  end

  def decode(
        <<1, scheme, generic, specific, library, major, minor, fw_major, fw_minor,
          manufacturer::16, product_type::16, product::16, public_len,
          public::binary-size(public_len), secure_len, secure::binary-size(secure_len)>>
      )
      when scheme in [1, 2, 3, 7, 255] and public_len <= 246 and secure_len <= 38 do
    {:ok,
     %{
       scheme: scheme,
       generic: generic,
       specific: specific,
       public: :binary.bin_to_list(public),
       secure: :binary.bin_to_list(secure),
       version: {library, major, minor, fw_major, fw_minor},
       manufacturer: manufacturer,
       product_type: product_type,
       product: product
     }}
  end

  def decode(_), do: {:error, :invalid_application_info}

  def supports?(info, cc, :local), do: cc in info.public or cc in info.secure

  def supports?(info, cc, scheme),
    do: cc in info.public or (scheme == info.scheme and cc in info.secure)

  def version(info, cc, scheme),
    do: if(supports?(info, cc, scheme), do: Map.get(@versions, cc, 0), else: 0)

  def query_command?(%{name: name}),
    do: name in [:version_get, :version_command_class_get, :manufacturer_specific_get]

  def report(info, %{name: :application_node_info_get}, :local) do
    classes =
      CommandClasses.command_class_list_from_binary(
        <<:erlang.list_to_binary(info.public)::binary, 0xF1, 0,
          :erlang.list_to_binary(info.secure)::binary>>
      )

    Commands.create(:application_node_info_report, command_classes: classes)
  end

  def report(info, %{name: :version_command_class_get} = command, scheme) do
    if scheme == :local or supports?(info, 0x86, scheme) do
      cc = Command.param!(command, :command_class)

      Commands.create(:version_command_class_report,
        command_class: cc,
        version: version(info, CommandClasses.to_byte(cc), scheme)
      )
    else
      {:error, :unsupported_backend_command}
    end
  end

  def report(info, %{name: :version_get}, scheme) do
    with true <- supports?(info, 0x86, scheme),
         {7, major, minor, fw_major, fw_minor} when major > 0 <- info.version do
      Commands.create(:version_report,
        library_type: :bridge_controller,
        protocol_version: "#{major}.#{minor}",
        firmware_version: "#{fw_major}.#{fw_minor}"
      )
    else
      _ -> {:error, :unsupported_backend_command}
    end
  end

  def report(info, %{name: :manufacturer_specific_get}, scheme) do
    if supports?(info, 0x72, scheme) do
      Commands.create(:manufacturer_specific_report,
        manufacturer_id: info.manufacturer,
        product_type_id: info.product_type,
        product_id: info.product
      )
    else
      {:error, :unsupported_backend_command}
    end
  end
end
