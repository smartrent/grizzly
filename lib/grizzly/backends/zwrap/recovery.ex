defmodule Grizzly.Backends.Zwrap.Recovery do
  @moduledoc """
  Console startup diagnostics, available even when the native runtime failed to start.

  This is an observation of the host files and last startup attempt, not an
  independent live radio audit. It never opens the UART or database, changes a
  journal or prints security material. The full repair facade is separate work.
  """

  @doc "Inspect the last native startup attempt and persistence marker metadata."
  @spec status(Path.t()) :: map()
  def status(data_dir) do
    path = Path.join(data_dir, "resource_directory.db") |> Path.expand()

    %{
      last_startup: last_startup(path),
      backend_running?: is_pid(Process.whereis(Grizzly.Backends.Zwrap)),
      maintenance: marker(path <> ".host-maintenance"),
      transition: marker(path <> ".host-transition"),
      directory: metadata(path),
      configuration: metadata(Path.join(data_dir, "zw_conf.conf")),
      provisioning: metadata(Path.join(data_dir, "provisioning_list_store.dat"))
    }
  end

  @doc false
  def record_startup(path, result) do
    :persistent_term.put({__MODULE__, :startup}, {Path.expand(path), result})
  end

  defp last_startup(path) do
    case :persistent_term.get({__MODULE__, :startup}, nil) do
      {^path, result} -> result
      _ -> :not_observed
    end
  end

  defp metadata(path) do
    case File.lstat(path) do
      {:ok, info} -> %{type: info.type, size: info.size}
      {:error, reason} -> {:error, reason}
    end
  end

  # Do not expose arbitrary contents as a marker; only known fixed messages.
  defp marker(path) do
    case metadata(path) do
      %{type: :regular, size: size} when size <= 64 ->
        case File.read(path) do
          {:ok, bytes} -> classify(bytes)
          error -> error
        end

      other ->
        other
    end
  end

  defp classify("v1 acquiring read\n"), do: :acquiring_read
  defp classify("v1 acquiring read\nread-or-rollback\n"), do: :read_or_rollback
  defp classify("v1 inclusion pending\n"), do: :inclusion_pending
  defp classify("v1 exclusion pending\n"), do: :exclusion_pending
  defp classify("v1 reset pending\n"), do: :reset_pending
  defp classify("v1 failed_remove pending\n"), do: :failed_remove_pending
  defp classify("v1 shutdown pending\n"), do: :shutdown_pending
  defp classify("v1 acquiring write\n"), do: :acquiring_write
  defp classify("v1 acquiring write\ncommitted\n"), do: :committed_write
  defp classify("v1 acquiring write\nread-or-rollback\n"), do: :write_or_rollback
  defp classify(_), do: :unrecognized
end
