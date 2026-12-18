defmodule QPBX.Migration.Archive do
  @moduledoc """
  A `.tar.gz` another PBX wrote (a FreePBX backup, a FusionPBX export), read without unpacking
  it: `entries/1` lists the regular files with their sizes, `read/2` reads the chosen ones into
  memory after checking their sizes from the listing. No path from the archive reaches the disk.
  """

  # The largest file read, and all files read together.
  @max_file 20 * 1024 * 1024
  @max_total 150 * 1024 * 1024

  @doc """
  Whether an entry is worth reading: a recording larger than a prompt may be (the platform's
  limit) is left out, so one long file costs only itself, not the whole import (the report then
  names it as not read).
  """
  def fits?({name, size}),
    do: not String.ends_with?(name, ".wav") or size <= QPBX.Core.max_upload(:audio)

  @doc """
  `{:ok, [{name, size}]}` of the archive's regular files, the archive's error, or
  `{:error, {:too_large, "backup"}}` when listing it needs more than `max_mb` (128 MB: about half
  a million entries; a backup has thousands, and a small archive of millions of empty ones would
  otherwise take the whole node down while being listed).
  """
  # sobelow_skip ["DOS.Tar"]
  def entries(path, max_mb \\ 128) do
    words = div(max_mb * 1024 * 1024, :erlang.system_info(:wordsize))

    # Monitored, never linked: a listing killed for its size is a refused archive, not a crash.
    {pid, ref} =
      spawn_monitor(fn ->
        Process.flag(:max_heap_size, %{size: words, kill: true, error_logger: false})
        exit({:listed, list(path)})
      end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:listed, result}} -> result
      {:DOWN, ^ref, :process, ^pid, _} -> {:error, {:too_large, "backup"}}
    end
  end

  defp list(path) do
    with {:ok, table} <- :erl_tar.table(String.to_charlist(path), [:compressed, :verbose]),
         do: {:ok, for({name, :regular, size, _, _, _, _} <- table, do: {to_string(name), size})}
  end

  @doc """
  The `wanted` entries (`[{name, size}]` from `entries/1`) read into `%{name => binary}`, or
  `{:error, {:too_large, name}}` (one file over 20 MB; `"backup"` for over 150 MB in all).
  """
  # sobelow_skip ["DOS.Tar"]
  # Only chosen entries are read, into memory (nothing is written), after their sizes.
  def read(path, wanted) do
    with :ok <- sizes(wanted),
         {:ok, files} <-
           :erl_tar.extract(String.to_charlist(path), [
             :compressed,
             :memory,
             {:files, Enum.map(wanted, fn {n, _} -> String.to_charlist(n) end)}
           ]) do
      {:ok, Map.new(files, fn {n, bin} -> {to_string(n), bin} end)}
    end
  end

  defp sizes(wanted) do
    case Enum.find(wanted, fn {_, s} -> s > @max_file end) do
      {name, _} ->
        {:error, {:too_large, name}}

      nil ->
        if Enum.sum(Enum.map(wanted, &elem(&1, 1))) > @max_total,
          do: {:error, {:too_large, "backup"}},
          else: :ok
    end
  end
end
