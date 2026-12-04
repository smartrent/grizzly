defmodule Grizzly.Backends.Zwrap.Journal do
  @moduledoc false

  # A synced file does not establish durability of its directory entry. Sync
  # the parent before admitting work and after retiring a confirmed operation.
  def open(path, bytes) do
    with {:ok, io} <- File.open(path, [:exclusive, :write, :binary]) do
      case persist(io, path, bytes) do
        :ok ->
          {:ok, io}

        error ->
          File.close(io)
          # Keep a partial/uncertain marker fail-closed.
          error
      end
    end
  end

  def create(path, bytes) do
    with {:ok, io} <- open(path, bytes), do: File.close(io)
  end

  def remove(path) do
    with :ok <- File.rm(path), do: sync_parent(path)
  end

  def absent?(path), do: File.lstat(path) == {:error, :enoent}

  defp persist(io, path, bytes) do
    with :ok <- IO.binwrite(io, bytes),
         :ok <- :file.sync(io),
         do: sync_parent(path)
  end

  defp sync_parent(path) do
    with {:ok, directory} <- :file.open(Path.dirname(path), [:read, :raw, :directory]) do
      try do
        :file.sync(directory)
      after
        :file.close(directory)
      end
    end
  end
end
