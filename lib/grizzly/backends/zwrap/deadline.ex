defmodule Grizzly.Backends.Zwrap.Deadline do
  @moduledoc false

  # A host admission deadline, not a native cancellation or an on-air TX deadline.
  def stamp(opts) do
    timeout = Keyword.get(opts, :timeout, 15_000)

    unless is_integer(timeout) and timeout >= 0 do
      raise ArgumentError, "expected a non-negative timeout in milliseconds"
    end

    Keyword.put(opts, :deadline_at, System.monotonic_time(:millisecond) + timeout)
  end

  def ensure(opts) do
    if Keyword.has_key?(opts, :deadline_at), do: opts, else: stamp(opts)
  end

  def remaining(opts),
    do: max(Keyword.fetch!(opts, :deadline_at) - System.monotonic_time(:millisecond), 0)

  def expired?(opts), do: remaining(opts) == 0
end
