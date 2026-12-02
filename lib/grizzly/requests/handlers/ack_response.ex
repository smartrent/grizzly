defmodule Grizzly.Requests.Handlers.AckResponse do
  @moduledoc """
  This handler is useful for most set commands that only needs to be
  acknowledged
  """
  @behaviour Grizzly.Requests.Handler

  @impl Grizzly.Requests.Handler
  def init(_, _) do
    {:ok, nil}
  end

  @impl Grizzly.Requests.Handler
  def handle_ack(_), do: {:complete, :ok}

  @impl Grizzly.Requests.Handler
  def handle_command(_, state), do: {:continue, state}
  @impl Grizzly.Requests.Handler
  def matches_command?(_, _), do: false
end
