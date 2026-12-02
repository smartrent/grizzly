defmodule Grizzly do
  # quokka:skip-module-reordering
  use TelemetryRegistry

  telemetry_event %{
    event: [:grizzly, :zip_gateway, :crash],
    description: "Emitted when the Z/IP Gateway process exits abnormally.",
    measurements: "N/A",
    metadata: "N/A"
  }

  telemetry_event %{
    event: [:grizzly, :zwave, :s2_resynchronization],
    description: "Emitted when an S2 resynchronization event occurs.",
    measurements: "%{system_time: non_neg_integer()}",
    metadata: "%{node_id: non_neg_integer(), reason: non_neg_integer()}"
  }

  @moduledoc """
  Send commands, subscribe to unsolicited events, and other helpers.

  ## Unsolicited Events

  In order to receive unsolicited events from the Z-Wave network you must subscribe to the
  corresponding command (e.g. `:battery_report`, `:alarm_report`, etc.).

  Whenever an unsolicited event is received from a device, subscribers will receive messages
  in the following format:

      {:grizzly, :event, %Grizzly.Report{}}

  The `Grizzly.Report` struct will contain the id of the sending node, a `Grizzly.ZWave.Command`
  struct with the command name and arguments, and any additional metadata. Refer to `Grizzly.Report`
  and `Grizzly.ZWave.Command` for details.

  ## Telemetry

  #{telemetry_docs()}
  """

  alias Grizzly.Connection
  alias Grizzly.Events
  alias Grizzly.FirmwareUpdates
  alias Grizzly.FirmwareUpdates.FirmwareUpdateRunner
  alias Grizzly.Inclusions
  alias Grizzly.Report
  alias Grizzly.VersionReports
  alias Grizzly.VirtualDevices
  alias Grizzly.ZWave
  alias Grizzly.ZWave.Command
  alias Grizzly.ZWave.Commands
  alias Grizzly.ZWave.Commands.RssiReport
  alias Grizzly.ZWave.CommandSpec

  import Grizzly.VersionReports, only: [is_extra_command: 1]

  @typedoc """
  The response from sending a Z-Wave command.

  When everything is okay the response will be `{:ok, Grizzly.Report{}}`. For
  documentation about a report see `Grizzly.Report` module.

  When there are errors the response will be in the pattern of
  `{:error, reason}`.

  Three reasons that Grizzly supports for all commands are `:nack_response`,
  `:update_firmware`, and `:including`.

  ### Including

  An `:including` response means that the controller is in inclusion, exclusion,
  or learn mode and cannot process any commands. Either cancel the inclusion (see
  `Grizzly.Inclusions`) or wait until the inclusion is complete before trying again.

  ### Nack response

  A `:nack_response` normally means that the Z-Wave node that you were trying
  to send a command to is unreachable and did not receive your command at all.
  This could mean that the Z-Wave network is overloaded and you should reissue
  the command, the device is too far from the controller, or the device is no
  longer part of the Z-Wave network (e.g. due to a factory reset).

  By default, Grizzly will retry the command twice before sending returning a
  `:nack_response`. This is configurable via the `:retries` command option in
  the `Grizzly.send_command/4` function. This helps increase the reliability of
  sending commands during Z-Wave network congestion.

  ### Queue full

  Sleeping devices can only receive commands when they are wake up, so Z/IP Gateway
  queues commands to be sent when it receives a wake up notification from the device.
  However, it will only queue a limited number of commands. A `:queue_full` response
  is returned in this situation.
  """
  @type send_command_response() :: {:ok, Report.t()} | {:error, send_command_error()}

  @type send_command_error() ::
          :including
          | :firmware_updating
          | :nack_response
          | :queue_full
          | :timeout
          | :unsupported_backend_command
          | :unsupported_backend_operation
          | :unsupported_backend_option
          | :backend_down
          | :busy
          | :invalid_node_id
          | :payload_too_large
          | :invalid_backend_argument

  @type seq_number() :: non_neg_integer()

  @type zwave_node_id() :: non_neg_integer()
  @type virtual_node_id() :: VirtualDevices.id()
  @type node_id() :: zwave_node_id() | virtual_node_id()

  @typedoc """
  A custom handler for the command.

  See the `Grizzly.CommandHandler` behaviour for more documentation.
  """
  @type handler_spec() :: {module(), args :: any()}

  @type handler() :: module() | handler_spec()

  @type connection_mode() :: :sync | :async | :binary

  @typedoc """
  Options for `Grizzly.send_command/4`.

  * `:timeout` - Time (in milliseconds) to wait for an ACK or report before timing out.
    Maximum 140 seconds. Default `15_000`.
  * `:retries` - Number of retries in case the node responds with a NACK. Default `0`.
  * `:handler` - A custom response handler (see `Grizzly.CommandHandler`). Ignored if
    `supervision?` is true.
  * `:transmission_stats` - If true, transmission stats will be included with the
    returned report (if available). Default `false`.
  * `:supervision?` - Whether to use Supervision CC encapsulation. Default `false`.
  * `:status_updates?` - If true, the calling process will receive messages when
    a supervision status update is received from the destination node. Default `false`.
  * `:mode` - The connection mode to use when sending the command. Defaults to `:sync`.
    Using `:async` will result in the returned `Grizzly.Report` always having a type of
    `:queued_delay`.
  * `:more_info` - If true, this will set the more info flag in the Z/IP Packet, which
    will cause Z/IP Gateway to wait (at least) 3 seconds after sending the command before
    putting the target node back to sleep. Only useful for wakeup devices. Default `false`.
  """
  @type command_opt() ::
          {:timeout, non_neg_integer()}
          | {:retries, non_neg_integer()}
          | {:handler, module() | handler_spec()}
          | {:transmission_stats, boolean()}
          | {:supervision?, boolean()}
          | {:status_updates?, boolean()}
          | {:mode, connection_mode()}
          | {:more_info, boolean()}
          | {:destination, ZWave.endpoint_id()}

  @type command :: atom()

  @doc """
  Guard for checking if device is a virtual device or not
  """
  @doc group: "Node Info"
  defguard is_virtual_device(device_id) when is_tuple(device_id)

  @doc """
  Check to if the device id is a virtual device or a regular Z-Wave devices
  """
  @doc group: "Node Info"
  @spec virtual_device?(:gateway | ZWave.node_id() | VirtualDevices.id()) :: boolean()
  def virtual_device?(device_id) do
    is_virtual_device(device_id)
  end

  @doc """
  Send a command to the node via the node id or to Z/IP Gateway.

  ## Arguments

  * `node_id` - The node id to send the command to. If `:gateway` is passed, the command
    will be sent to the locally running Z/IP Gateway -- this is useful if this controller
    has a node id other than 1.

  * `command` - The command to send. See `Grizzly.ZWave.Commands` for a list of available commands
    and their associated modules.

  * `args` - A list of arguments to pass to the command. See the associated command module
    for details.

  * `opts` - A keyword list of options to control how the command is sent and processed.
    See `t:Grizzly.command_opt/0` for details.

  ## Usage

      # A command with no arguments or options:
      Grizzly.send_command(node_id, :switch_binary_get)

      # ... with arguments:
      Grizzly.send_command(node_id, :switch_binary_set, value: :off)

      # ... with arguments and options:
      Grizzly.send_command(node_id, :switch_binary_get, [], timeout: 10_000, retries: 5)


  ## Return values and errors

  Following are the most common return values and errors that you will see. For a
  complete list, see `t:Grizzly.send_command_response/0`.

  * `{:ok, Grizzly.Report.t()}` - the command was sent and the Z-Wave device
      responded with an ACK or a report. See `Grizzly.Report` for more information.
  * `{:error, :including}` - the Z-Wave controller is currently in inclusion or exclusion mode
  * `{:error, :firmware_updating}` - the Z-Wave controller is undergoing a firmware update
  * `{:error, reason}` - see `t:Grizzly.send_command_response/0`
  """
  @doc group: "Commands"
  @spec send_command(
          ZWave.node_id() | :gateway | VirtualDevices.id(),
          command(),
          args :: list(),
          [command_opt()]
        ) ::
          send_command_response()
  def send_command(node_id, command_name, args \\ [], opts \\ [])

  def send_command(node_id, command_name, args, _opts) when is_virtual_device(node_id) do
    with {:ok, command} <- Commands.create(command_name, args) do
      VirtualDevices.send_command(node_id, command)
    end
  end

  def send_command(
        :gateway,
        :version_command_class_get,
        [command_class: command_class],
        opts
      )
      when is_extra_command(command_class) do
    if Grizzly.Backend.zwrap?() do
      send_command_via_connection(
        :gateway,
        :version_command_class_get,
        [command_class: command_class],
        opts
      )
    else
      {:ok, version_report} = VersionReports.version_report_for(command_class)

      {:ok,
       %Report{command: version_report, node_id: :gateway, status: :complete, type: :command}}
    end
  end

  def send_command(node_id, command_name, args, opts) do
    send_command_via_connection(node_id, command_name, args, opts)
  end

  defp send_command_via_connection(node_id, command_name, args, opts) do
    # always open a connection. If the connection is already opened this
    # will not establish a new connection

    open_opts = Keyword.take(opts, [:mode])

    with :ok <- can_send_command?(),
         {:ok, spec} <- Commands.spec_for(command_name),
         {:ok, command} <- Command.new(spec, args),
         {:ok, _} <- Connection.open(node_id, open_opts) do
      opts = Keyword.merge([handler: CommandSpec.handler_spec(spec)], opts)
      Connection.send_command(node_id, command, opts)
    end
  end

  @doc false
  @spec send_async_command_via(GenServer.name(), ZWave.node_id(), command(), list(), [
          command_opt()
        ]) ::
          send_command_response()
  def send_async_command_via(conn, node_id, command_name, args \\ [], opts \\ []) do
    with :ok <- can_send_command?(),
         {:ok, spec} <- Commands.spec_for(command_name),
         {:ok, command} <- Command.new(spec, args) do
      opts = Keyword.merge([handler: CommandSpec.handler_spec(spec)], opts)
      Connection.send_async_command_via(conn, node_id, command, opts)
    end
  end

  @doc """
  Send a raw binary to the Z-Wave node.

  This function does not block and expects the sending process to handle the
  lifecycle of the command being sent. This maximizes control but minimizes
  safety and puts things such as timeouts, retries, and response handling in
  the hand of the calling process.

  When sending a binary command to a Z-Wave node, the binary must be encapsulated
  in a Z/IP Packet (see `Grizzly.ZWave.Commands.ZIPPacket`).

      seq_no = 0x01
      {:ok, my_command} = Grizzly.ZWave.Commands.SwitchBinaryGet.new()
      {:ok, packet} = Grizzly.ZWave.Commands.ZIPPacket.with_zwave_command(my_command, seq_no)
      binary = Grizzly.ZWave.to_binary(packet)

      Grizzly.send_binary(node_id, binary)

  This can be useful when you need very fine-grained control of the outgoing Z/IP Packet,
  if you need to send a command that has not been implemented in Grizzly yet (contributions
  are welcome!), or for debugging purposes.

  After sending a binary packet the calling process will receive a message in the form of:

      {:grizzly, :binary_response, <<...>>}
  """
  @doc group: "Commands"
  @spec send_binary(ZWave.node_id(), binary()) :: :ok | {:error, :including | :firmware_updating}
  def send_binary(node_id, binary) do
    with :ok <- can_send_command?() do
      with {:ok, _} <- Connection.open(node_id, mode: :binary) do
        Connection.send_binary(node_id, binary)
      end
    end
  end

  @doc """
  List all supported Z-Wave commands.
  """
  @doc group: "Commands"
  @spec list_commands() :: [atom()]
  def list_commands() do
    Map.keys(Commands.builtin_commands())
  end

  @doc """
  List the supported Z-Wave commands for a particular command class.
  """
  @doc group: "Commands"
  @spec commands_for_command_class(atom()) :: [atom()]
  def commands_for_command_class(command_class_name) do
    Commands.builtin_commands()
    |> Enum.filter(fn {_name, spec} ->
      spec.command_class == command_class_name
    end)
    |> Keyword.keys()
  end

  @doc """
  Sends a no-op command to the given node to check its reachability. Transmission
  stats are enabled by default.
  """
  @doc group: "Commands"
  @spec ping(ZWave.node_id(), [command_opt()]) :: send_command_response()
  def ping(node_id, opts \\ []) do
    opts = Keyword.put_new(opts, :transmission_stats, true)
    send_command(node_id, :no_operation, [], opts)
  end

  @doc """
  Reports the gateway's current background RSSI (noise).
  """
  @doc group: "Network Info"
  @spec background_rssi() :: {:ok, [RssiReport.param()]} | {:error, any()}
  def background_rssi() do
    case send_command(:gateway, :rssi_get) do
      {:ok, %Report{command: %ZWave.Command{params: params}}} ->
        {:ok, params}

      {_, %Grizzly.Report{type: :timeout}} ->
        {:error, :timeout}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Starts the Z/IP Gateway process if it is not already running.
  """
  @doc group: "Z/IP Gateway"
  @spec start_zipgateway :: :ok | {:error, atom()}
  def start_zipgateway(), do: Grizzly.Backend.zipgateway_operation(:start_zipgateway)

  @doc """
  Restarts the Z/IP Gateway process. An error will be raised if `Grizzly.ZIPGateway.Supervisor`
  is not running.
  """
  @doc group: "Z/IP Gateway"
  @spec restart_zipgateway :: :ok
  def restart_zipgateway(),
    do: Grizzly.Backend.zipgateway_operation(:restart_zipgateway)

  @doc "Stops the Z/IP Gateway process if it is running."
  @doc group: "Z/IP Gateway"
  @spec stop_zipgateway :: :ok
  def stop_zipgateway(), do: Grizzly.Backend.zipgateway_operation(:stop_zipgateway)

  @doc "Is the selected controller backend ready?"
  @spec ready?() :: boolean()
  defdelegate ready?(), to: Grizzly.Backend

  @doc "Is Z/IP Gateway ready?"
  @doc group: "Z/IP Gateway"
  @spec zipgateway_ready?() :: boolean()
  def zipgateway_ready?(), do: not Grizzly.Backend.zwrap?() and Grizzly.Backend.ready?()

  @doc "Get the current inclusion status."
  @doc group: "Network Info"
  @spec inclusion_status() :: Inclusions.status()
  defdelegate inclusion_status(), to: Inclusions.StatusServer, as: :get

  @doc "Get the listening mode of a node"
  @doc group: "Node Info"
  @spec listening_mode(integer) ::
          {:ok, Grizzly.Directory.Database.listening_mode()} | nil
  defdelegate listening_mode(node_id), to: Grizzly.Backend

  @doc group: "Node Info"
  defdelegate node_info(node_id, opts \\ []), to: Grizzly.Node, as: :get_info

  @doc "How long in milliseconds before a device firmware update times out because of inactivity"
  @spec firmware_update_progress_timeout() :: non_neg_integer()
  defdelegate firmware_update_progress_timeout(), to: FirmwareUpdateRunner, as: :progress_timeout

  @doc group: "Events"
  @spec subscribe(Events.subject() | [Events.subject()], Events.subscribe_opts()) :: :ok
  defdelegate subscribe(subject, opts \\ []), to: Events

  @doc group: "Events"
  @spec unsubscribe(Events.subject() | [Events.subject()]) :: :ok
  defdelegate unsubscribe(subject), to: Events

  @doc group: "Commands"
  defdelegate command_spec(command_name), to: Commands, as: :spec_for

  @doc group: "Commands"
  defdelegate command_spec!(command_name), to: Commands, as: :spec_for!

  @doc group: "Commands"
  defdelegate create_command(command_name, params \\ []), to: Commands, as: :create

  @doc group: "Commands"
  defdelegate create_command!(command_name, params \\ []), to: Commands, as: :create!

  @doc group: "Commands"
  defdelegate encode_command(command), to: ZWave, as: :to_binary

  @doc group: "Commands"
  defdelegate decode_command(binary), to: ZWave, as: :from_binary

  @doc group: "Network Info"
  defdelegate all_node_ids(), to: Grizzly.Network, as: :get_all_node_ids

  @doc group: "Network Info"
  defdelegate failed_node_ids(), to: Grizzly.Network, as: :report_failed_node_ids

  @doc """
  Whether Grizzly supports sending the given command with supervision.
  """
  @spec can_supervise_command?(Grizzly.command()) :: boolean()
  @doc group: "Commands"
  defdelegate can_supervise_command?(command_name),
    to: Grizzly.ZWave.Commands,
    as: :supports_supervision?

  @doc """
  Returns the Home ID as uppercase hexadecimal. Native builds read controller
  identity directly. Legacy builds use logs and return nil when unavailable.
  """
  @spec home_id() :: binary() | nil
  @doc group: "Network Info"
  defdelegate home_id(), to: Grizzly.Backend

  @doc """
  Returns assigned network keys as hexadecimal, only to the requesting caller.
  Native builds query the controller without log scraping. Legacy builds use
  gateway logs. Returns nil when unavailable. Treat the result as secret.
  """
  @doc group: "Network Info"
  @spec network_keys() :: [{Grizzly.NetworkKeys.key_type(), binary()}] | nil | {:error, atom()}
  defdelegate network_keys(), to: Grizzly.Backend

  @doc """
  Returns the network encryption keys formatted for use with the Zniffer application.
  See `Grizzly.ZIPGateway.LogMonitor.zniffer_network_keys/1` for more information.
  """
  @doc group: "Network Info"
  @spec zniffer_network_keys() :: binary() | nil | {:error, atom()}
  defdelegate zniffer_network_keys(), to: Grizzly.Backend

  @doc """
  Return the options `Grizzly.Supervisor` was started with. Returns nil if supervisor
  is not started.
  """
  @spec options() :: Grizzly.Options.t() | nil
  def options() do
    Agent.get(Grizzly.Options.Agent, &Function.identity/1)
  catch
    :exit, {:noproc, _} ->
      nil
  end

  @doc """
  Whether commands can currently be sent. Returns false when in inclusion mode
  or if a firmware update is in progress.
  """
  @doc group: "Network Info"
  @spec can_send_command?() :: :ok | {:error, :including | :firmware_updating}
  def can_send_command?() do
    including? = Inclusions.inclusion_running?()
    updating_firmware? = FirmwareUpdates.firmware_update_running?()

    case {including?, updating_firmware?} do
      {true, _} -> {:error, :including}
      {_, true} -> {:error, :firmware_updating}
      _ -> :ok
    end
  end
end
