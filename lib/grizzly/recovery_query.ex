defmodule Grizzly.RecoveryQuery do
  @moduledoc false
  # Multi-observation recovery tasks share one logical timeout. No additional
  # RF budget is granted at the second observation.
  def deadline(opts) do
    timeout = Keyword.get(opts, :timeout, 30_000)

    unless is_integer(timeout) and timeout >= 0,
      do: raise(ArgumentError, "expected a non-negative timeout in milliseconds")

    System.monotonic_time(:millisecond) + timeout
  end

  def options(opts, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining > 0,
      do: {:ok, Keyword.put(opts, :timeout, remaining)},
      else: {:error, :timeout}
  end

  def context() do
    Grizzly.Backend.recovery_context()
  catch
    :exit, _ -> {:error, :controller_unavailable}
  end

  def unchanged(context, deadline) do
    with {:ok, _} <- options([], deadline) do
      case context() do
        {:ok, ^context} -> :ok
        {:ok, _} -> {:error, :controller_changed}
        error -> error
      end
    end
  end
end
