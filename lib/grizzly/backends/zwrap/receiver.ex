defmodule Grizzly.Backends.Zwrap.Receiver do
  @moduledoc false
  use GenServer

  import Bitwise

  alias Grizzly.Backends.Zwrap, as: Backend
  alias Grizzly.Backends.Zwrap.Application
  alias Grizzly.Backends.Zwrap.Capabilities
  alias Grizzly.Report
  alias Grizzly.ZWave
  alias Grizzly.ZWave.Commands

  @max_leaves 64
  @max_peers 1024

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl GenServer
  def init(_) do
    GenServer.cast(Backend, {:receiver_started, self()})
    {:ok, %{epoch: nil, sessions: %{}}}
  end

  @impl GenServer
  def handle_cast({:frame, backend, epoch, ref, fields}, state) do
    state = process_frame(epoch, fields, state)
    GenServer.cast(backend, {:receive_done, ref})
    {:noreply, state}
  end

  defp process_frame(epoch, fields, state) do
    snapshot = Backend.receive_snapshot()

    state =
      if state.epoch == snapshot.epoch,
        do: state,
        else: %{state | epoch: snapshot.epoch, sessions: %{}}

    with true <-
           snapshot.available? and snapshot.controller == epoch and fields.epoch == snapshot.epoch,
         :ok <- context(fields, snapshot.controller_id),
         {:ok, commands} <- normalize(fields.frame) do
      Enum.reduce(commands, state, &dispatch(&1, fields, snapshot, &2))
    else
      _ ->
        dropped(:invalid_context_or_frame)
        state
    end
  rescue
    _ ->
      dropped(:handler_failed)
      state
  catch
    :exit, _ ->
      dropped(:handler_unavailable)
      state
  end

  # Validate the complete container before executing any of its children. This
  # avoids recursive public decoders, length/count ambiguity and partial effects.
  @doc false
  def normalize(frame) when is_binary(frame) and byte_size(frame) <= 2048,
    do: split(frame, 0, @max_leaves)

  def normalize(_), do: {:error, :invalid_frame}

  defp split(_, depth, _) when depth > 4, do: {:error, :nesting}
  defp split(_, _, budget) when budget < 1, do: {:error, :too_many_commands}

  defp split(<<0x8F, 1, count, rest::binary>>, depth, budget) when count > 0 do
    with {:ok, frames} <- children(rest, count, []),
         {:ok, commands, _} <- expand(frames, depth + 1, budget, []) do
      {:ok, commands}
    end
  end

  defp split(<<0x8F, _::binary>>, _, _), do: {:error, :invalid_multi_command}

  defp split(<<0x6C, 1, properties, length, inner::binary>>, _, _)
       when band(properties, 0x40) == 0 and byte_size(inner) == length and length >= 2,
       do: {:ok, [{:supervision, band(properties, 0x3F), inner}]}

  defp split(<<0x6C, 1, _::binary>>, _, _), do: {:error, :invalid_supervision}

  defp split(frame, _, _) when is_binary(frame) and byte_size(frame) in 2..2048,
    do: {:ok, [{:command, frame}]}

  defp split(_, _, _), do: {:error, :invalid_frame}

  defp children(<<>>, 0, acc), do: {:ok, Enum.reverse(acc)}

  defp children(<<length, frame::binary-size(length), rest::binary>>, count, acc)
       when count > 0 and length >= 2, do: children(rest, count - 1, [frame | acc])

  defp children(_, _, _), do: {:error, :invalid_children}

  defp expand([], _, budget, acc), do: {:ok, Enum.reverse(acc), budget}

  defp expand([frame | rest], depth, budget, acc) do
    with {:ok, commands} <- split(frame, depth, budget) do
      expand(rest, depth, budget - length(commands), Enum.reverse(commands, acc))
    end
  end

  defp context(f, controller) do
    valid =
      is_integer(f[:node_id]) and (f.node_id in 1..232 or f.node_id in 256..4000) and
        is_integer(f[:destination_node_id]) and f.destination_node_id in 0..65535 and
        (f.destination_node_id == controller or
           (is_integer(f[:rx_flags]) and band(f.rx_flags, 0x0C) in [4, 8])) and
        f[:destination_endpoint] == 0 and
        is_integer(f[:source_endpoint]) and f.source_endpoint in 0..127 and
        is_integer(f[:rx_flags]) and f.rx_flags in 0..255 and
        band(f.rx_flags, 0x40) == 0 and band(f.rx_flags, 0x0C) in [0, 4, 8] and
        f[:security_scheme] in [1, 2, 3, 7, 253, 255] and
        is_integer(f[:source_security_flags]) and f.source_security_flags in 0..255 and
        is_integer(f[:controller_security_flags]) and f.controller_security_flags in 0..255 and
        band(f.source_security_flags ||| f.controller_security_flags, 2) == 0

    if valid, do: :ok, else: {:error, :invalid_context}
  end

  defp dispatch({:command, bytes}, fields, snapshot, state) do
    execute(bytes, fields, snapshot, false)
    state
  end

  defp dispatch({:supervision, id, bytes}, fields, snapshot, state) do
    if authorize(bytes, fields) == :ok,
      do: supervise(id, bytes, fields, snapshot, state),
      else: state
  end

  defp supervise(id, bytes, fields, snapshot, state) do
    # Group IDs used by S2 multicast are deliberately not peer node identities.
    # Only the actual source and local endpoint/security association identify it.
    peer =
      {fields.node_id, fields.source_endpoint, fields.destination_endpoint,
       fields.security_scheme}

    previous = state.sessions[peer]
    single? = singlecast?(fields)

    cond do
      previous && previous.id == id ->
        # Ignore duplicate singlecasts. Report a multicast follow-up without
        # executing it again, and do not acknowledge a different payload.
        if single? and not previous.reported and previous.bytes == bytes do
          reported = reply_status(snapshot, fields, id, previous.status) == :ok
          put_in(state.sessions[peer].reported, reported)
        else
          state
        end

      is_nil(previous) and map_size(state.sessions) >= @max_peers ->
        # Do not evict execution history to make room for a new peer: that would
        # allow a retransmission to repeat a previously completed mutation.
        dropped(:supervision_capacity)
        state

      true ->
        case execute(bytes, fields, snapshot, true) do
          :discard ->
            state

          status ->
            reported = single? and reply_status(snapshot, fields, id, status) == :ok

            put_in(state.sessions[peer], %{
              id: id,
              status: status,
              reported: reported,
              bytes: bytes
            })
        end
    end
  end

  defp execute(bytes, fields, snapshot, supervised?) do
    with :ok <- authorize(bytes, fields),
         {:ok, command} <- decode(bytes),
         true <- not supervised? or Application.supervisable?(command) do
      case correlate(command, fields, snapshot) do
        :consumed -> :success
        :unmatched -> local(command, fields, snapshot)
        :indeterminate -> :fail
      end
    else
      {:error, :unauthorized} ->
        :discard

      {:error, %Grizzly.ZWave.DecodeError{}} when not supervised? ->
        raw_version_query(bytes, fields, snapshot)

      _ ->
        :no_support
    end
  rescue
    _ -> :fail
  catch
    :exit, _ -> :fail
  end

  defp raw_version_query(<<0x86, 0x13, cc>> = bytes, fields, snapshot) do
    with :ok <- authorize(bytes, fields),
         {:ok, info} <- Capabilities.query(snapshot),
         true <- Capabilities.supports?(info, 0x86, fields.security_scheme) do
      # Version v1 must answer unknown class IDs with zero too. Do not require
      # the public codec to know every possible requested class.
      reply_raw(
        snapshot,
        fields,
        <<0x86, 0x14, cc, Capabilities.version(info, cc, fields.security_scheme)>>
      )
    else
      _ -> :discard
    end
  end

  defp raw_version_query(_, _, _), do: :no_support

  defp decode(<<cc, _::binary>>) when cc in [0x34, 0x4D, 0x52, 0x54, 0x67],
    do: {:error, :unauthorized}

  defp decode(<<cc, _::binary>>) when cc in [0x8F, 0x60],
    do: {:error, :unsupported_wrapper}

  defp decode(<<0x98, cmd, _::binary>>) when cmd in [0x81, 0xC1],
    do: {:error, :unsupported_security_wrapper}

  defp decode(<<0x9F, 3, _::binary>>), do: {:error, :unsupported_security_wrapper}
  defp decode(<<0x6C, 1, _::binary>>), do: {:error, :nested_supervision}

  defp decode(<<0x8E, cmd, _group, body::binary>> = bytes) when cmd in [1, 4] do
    case :binary.split(body, <<0>>) do
      [_, endpoints] when rem(byte_size(endpoints), 2) != 0 or endpoints == <<>> ->
        {:error, :invalid_association_endpoints}

      _ ->
        ZWave.from_binary(bytes)
    end
  end

  defp decode(<<0x8E, cmd>>) when cmd in [1, 4], do: {:error, :invalid_association_group}
  defp decode(<<0x85, cmd>>) when cmd in [1, 4], do: {:error, :invalid_association_group}
  defp decode(bytes), do: ZWave.from_binary(bytes)

  defp authorize(<<cc, _::binary>>, fields) do
    common = band(fields.source_security_flags, fields.controller_security_flags)

    required =
      cond do
        band(common, 0x40) != 0 -> 3
        band(common, 0x20) != 0 -> 2
        band(common, 0x10) != 0 -> 1
        band(common, 1) != 0 -> 7
        true -> 255
      end

    allowed =
      cc not in [0x34, 0x4D, 0x52, 0x54, 0x67] and
        (fields.security_scheme == required or (required == 255 and fields.security_scheme == 253) or
           (cc in [0x5E, 0x98, 0x9F] and
              fields.security_scheme == 255))

    if allowed, do: :ok, else: {:error, :unauthorized}
  end

  defp correlate(command, fields, snapshot) do
    candidates =
      Enum.filter(
        snapshot.pending,
        &(&1.node_id == fields.node_id and
            &1.endpoint == fields.source_endpoint and
            is_integer(&1.admitted_sequence) and
            &1.admitted_sequence <= fields[:observed_sequence] and
            System.monotonic_time(:millisecond) < &1.deadline_at)
      )

    Enum.reduce_while(candidates, :unmatched, fn entry, _ ->
      case try_request(entry, command) do
        :unmatched -> {:cont, :unmatched}
        result -> {:halt, result}
      end
    end)
  end

  defp try_request(entry, command) do
    GenServer.call(entry.pid, {:receive_command, entry.ref, entry.attempt, command}, 5_000)
  catch
    :exit, {:noproc, _} -> :unmatched
    # A timeout is not evidence of rejection; never redeliver indeterminate work.
    :exit, _ -> :indeterminate
  end

  defp local(command, fields, snapshot) do
    for {pid, session} <- snapshot.sessions,
        session.node == fields.node_id and session.endpoint == fields.source_endpoint and
          command.name in session.commands do
      send(pid, {:backend_session, command})
    end

    {status, actions} =
      Application.execute(fields.node_id, command, snapshot, fields.security_scheme)

    Enum.reduce(actions, status, fn action, status ->
      if run_action(action, fields, snapshot) == :ok, do: status, else: :fail
    end)
  end

  defp run_action({:notify, command}, fields, _snapshot),
    do: Grizzly.Events.broadcast_report(Report.unsolicited(fields.node_id, command))

  defp run_action({:send, command}, fields, snapshot), do: reply(snapshot, fields, command)

  defp reply_status(snapshot, fields, id, status) do
    {:ok, command} =
      Commands.create(:supervision_report,
        session_id: id,
        status: status,
        more_status_updates: :last_report,
        duration: 0
      )

    reply(snapshot, fields, command)
  end

  defp reply(snapshot, fields, command), do: reply_raw(snapshot, fields, ZWave.to_binary(command))

  defp reply_raw(snapshot, fields, bytes) do
    if singlecast?(fields) do
      snapshot.api.send_data_appl_with_options(
        snapshot.controller,
        fields.node_id,
        bytes,
        nil,
        security_scheme: fields.security_scheme,
        source_endpoint: fields.destination_endpoint,
        destination_endpoint: fields.source_endpoint,
        low_power: band(fields.rx_flags, 2) != 0
      )
    else
      :ok
    end
  catch
    :exit, _ -> {:error, :reply_unavailable}
  end

  defp singlecast?(fields), do: band(fields.rx_flags, 0x0C) == 0

  defp dropped(reason),
    do: Grizzly.Events.broadcast_event(:native_event, %{event: :receive_dropped, reason: reason})
end
