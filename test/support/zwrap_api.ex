defmodule GrizzlyTest.ZwrapAPI do
  @moduledoc false
  use Agent

  def start_link(opts) do
    owner = Keyword.fetch!(opts, :owner)
    send(owner, {:zwrap_started, opts})

    Agent.start_link(fn ->
      %{
        owner: owner,
        subscriber: nil,
        result: :ok,
        admit: true,
        operation: nil,
        next_operation: 0,
        identity: {1, <<1, 2, 3, 4>>}
      }
    end)
  end

  def subscribe(controller) do
    subscriber = self()
    Agent.update(controller, &%{&1 | subscriber: subscriber})
  end

  # Explicit unsecure-root fixture; production never synthesizes RX context.
  def emit(controller, :unsolicited_frame_received, fields) do
    defaults = %{
      destination_node_id: 1,
      source_endpoint: 0,
      destination_endpoint: 0,
      security_scheme: 255,
      rx_flags: 0,
      source_security_flags: 0,
      controller_security_flags: 0
    }

    subscriber = Agent.get(controller, & &1.subscriber)

    send(
      subscriber,
      {:zwrap, :unsolicited_frame_received,
       Map.merge(defaults, fields)
       |> Map.put_new(:observed_at, System.monotonic_time(:millisecond))
       |> Map.put_new(:observed_sequence, System.unique_integer([:monotonic, :positive]))}
    )
  end

  def emit(controller, event, fields) do
    Agent.update(controller, &emit_event(&1, event, fields))
  end

  # The real wrapper publishes lifecycle events from one controller process.
  # Preserve that order in scripted tests, even when the driver runs on an
  # independent BEAM scheduler and completes an operation immediately.
  defp emit_event(state, event, fields) do
    %{subscriber: subscriber, operation: operation} = state

    lifecycle? =
      event in [
        :inclusion_status,
        :inclusion_keys_report,
        :inclusion_dsk_report,
        :node_remove_status,
        :failed_node_remove_status,
        :set_default,
        :control_complete,
        :network_update_request_status,
        :node_neighbor_update_status
      ]

    fields =
      if lifecycle? and operation,
        do: Map.put_new(fields, :operation_id, operation.operation_id),
        else: fields

    state =
      if event == :set_default and fields[:result] == :success and
           fields[:operation_id] == operation[:operation_id] do
        %{state | identity: {1, fields.home_id}}
      else
        state
      end

    fields =
      if event == :send_data_appl_complete,
        do: Map.put_new(fields, :observed_at, System.monotonic_time(:millisecond)),
        else: fields

    fields =
      if event in [:mailbox_admitted, :send_data_appl_complete],
        do:
          Map.put_new(fields, :observed_sequence, System.unique_integer([:monotonic, :positive])),
        else: fields

    send(subscriber, {:zwrap, event, fields})

    terminal? =
      event in [
        :node_remove_status,
        :failed_node_remove_status,
        :set_default,
        :control_complete,
        :network_update_request_status,
        :node_neighbor_update_status
      ] or
        (event == :inclusion_status and fields[:status] in [:done, :failed, :security_failed])

    # Tests may send malformed outcomes deliberately; keep their ownership until
    # a well-formed terminal callback is explicitly supplied.
    valid? = event != :inclusion_status or valid_classes?(fields[:command_class_bytes], 35)

    if terminal? and operation != nil and fields[:operation_id] == operation.operation_id and
         valid? do
      send(subscriber, {:zwrap, :management_event, Map.put(operation, :active, false)})
      %{state | operation: nil}
    else
      state
    end
  end

  defp valid_classes?([], _), do: true
  defp valid_classes?([v | rest], n) when v in 0..255 and n > 0, do: valid_classes?(rest, n - 1)
  defp valid_classes?(_, _), do: false

  def management_start(controller, function, opts) do
    Agent.get_and_update(controller, fn state ->
      args = if opts[:node_id], do: [opts[:node_id]], else: []

      if state.result == :ok do
        id = state.next_operation + 1

        operation = %{
          operation_id: id,
          kind: function,
          active: true,
          autonomous: false,
          node_id: opts[:node_id] || 0
        }

        send(state.subscriber, {:zwrap, :management_event, operation})
        send(state.owner, {:native_call, function, args})
        {{:ok, id}, %{state | operation: operation, next_operation: id}}
      else
        send(state.owner, {:native_call, function, args})
        {state.result, state}
      end
    end)
  end

  def management_cancel(controller, id) do
    state = Agent.get(controller, & &1)

    if state.operation && state.operation.operation_id == id do
      fn_name =
        if state.operation.kind == :start_exclusion, do: :abort_exclusion, else: :abort_inclusion

      send(state.owner, {:native_call, fn_name, []})
      state.result
    else
      {:error, :busy}
    end
  end

  def shutdown(controller) do
    send(Agent.get(controller, & &1.owner), {:native_call, :shutdown, []})
    GenServer.stop(controller)
  end

  def result(controller, result), do: Agent.update(controller, &%{&1 | result: result})

  def get_network_keys(controller),
    do:
      Agent.get(controller, fn state ->
        {:ok,
         Map.put_new(Map.get(state, :keys, %{assigned_key_mask: 0}), :home_id, <<1, 2, 3, 4>>)}
      end)

  def keys(controller, keys), do: Agent.update(controller, &Map.put(&1, :keys, keys))

  def defer_maintenance(controller),
    do: Agent.update(controller, &Map.put(&1, :defer_maintenance, true))

  def maintenance_acquire(controller) do
    state = Agent.get(controller, & &1)

    if state[:defer_maintenance] do
      send(state.owner, {:maintenance_waiting, self()})

      receive do
        :continue_maintenance -> :ok
      end
    end

    {:error, :busy}
  end

  def control(_controller, :idle, []), do: {:ok, <<1>>}
  def control(_controller, :controller_role, []), do: {:ok, <<20, 1::16>>}

  def control(controller, :capabilities, []) do
    {id, home} = Agent.get(controller, & &1.identity)
    {:ok, <<5, id::16, 160::16, home::binary, 0xFFFF9::32>>}
  end

  def control(controller, :application_info, []) do
    Agent.get(controller, fn state ->
      {:ok,
       Map.get(
         state,
         :application_info,
         <<1, 255, 2, 7, 7, 7, 18, 8, 0, 271::16, 1::16, 2::16, 5, 0x55, 0x56, 0x9F, 0x86, 0x72,
           0>>
       )}
    end)
  end

  def control(controller, operation, opts) do
    %{owner: owner, result: result} = Agent.get(controller, & &1)
    send(owner, {:native_call, :control, [operation, opts]})
    if result == :ok, do: {:ok, <<>>}, else: result
  end

  def application_info(controller, value),
    do: Agent.update(controller, &Map.put(&1, :application_info, value))

  def defer_admission(controller), do: Agent.update(controller, &%{&1 | admit: false})

  # This fixture scripts acceptance/admission; it never implements a queue or
  # wake policy. Scheduler contracts are exercised against the real C mailbox.
  def mailbox_submit(controller, node, payload, context, deadline) do
    %{owner: owner, result: result, admit: admit} = Agent.get(controller, & &1)
    if result == :ok and admit, do: emit(controller, :mailbox_admitted, %{context: context})
    send(owner, {:native_call, :mailbox_submit, [node, payload, context, deadline]})
    if result == :ok, do: {:ok, System.unique_integer([:positive])}, else: result
  end

  def mailbox_release(controller, token) do
    send(Agent.get(controller, & &1.owner), {:native_call, :mailbox_release, [token]})
    :ok
  end

  def mailbox_hold(controller, node, lease) do
    send(Agent.get(controller, & &1.owner), {:native_call, :mailbox_hold, [node, lease]})
    {:ok, if(lease == 0, do: System.unique_integer([:positive]), else: lease)}
  end

  def mailbox_release_lease(controller, lease) do
    send(Agent.get(controller, & &1.owner), {:native_call, :mailbox_release_lease, [lease]})
    :ok
  end

  for {name, arity} <- [
        send_data_appl: 4,
        send_data_appl_with_options: 5,
        start_secure_inclusion: 1,
        start_unsecure_inclusion: 1,
        abort_inclusion: 1,
        start_exclusion: 1,
        abort_exclusion: 1,
        grant_inclusion_keys: 3,
        accept_authenticated_dsk: 2,
        accept_unauthenticated_dsk: 1,
        set_default: 1,
        remove_failed_node: 2,
        add_provision: 3,
        delete_provision: 2,
        get_provision: 2,
        iter_get_provision: 3,
        get_node_list: 1,
        get_node_info: 3
      ] do
    args = Macro.generate_arguments(arity - 1, __MODULE__)

    def unquote(name)(controller, unquote_splicing(args)) do
      %{owner: owner, result: result} = Agent.get(controller, & &1)
      send(owner, {:native_call, unquote(name), [unquote_splicing(args)]})
      result
    end
  end
end
