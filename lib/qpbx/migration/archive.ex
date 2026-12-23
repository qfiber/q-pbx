defmodule QPBX.Migration.Archive do
  @moduledoc """
  A `.tar.gz` or `.zip` another PBX wrote (a FreePBX or 3CX backup, a FusionPBX export; told
  apart by the zip's first bytes), read without unpacking it: `entries/1` lists the regular files with their sizes, `read/2` reads the chosen ones into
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
  def entries(path, max_mb \\ 128),
    do: limited(max_mb, fn -> if(zip?(path), do: list_zip(path), else: list(path)) end)

  @doc "Whether the file at `path` is a zip."
  # sobelow_skip ["Traversal.FileModule"]
  # The path is the caller's own temporary copy; two bytes are read.
  def zip?(path) do
    case File.open(path, [:read, :binary], &IO.binread(&1, 2)) do
      {:ok, "PK"} -> true
      _ -> false
    end
  end

  # Monitored, never linked: work killed for its size is a refused archive, not a crash.
  defp limited(max_mb, fun) do
    words = div(max_mb * 1024 * 1024, :erlang.system_info(:wordsize))

    {pid, ref} =
      spawn_monitor(fn ->
        Process.flag(:max_heap_size, %{
          size: words,
          kill: true,
          error_logger: false,
          include_shared_binaries: true
        })

        exit({:done, fun.()})
      end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:done, result}} -> result
      {:DOWN, ^ref, :process, ^pid, :killed} -> {:error, {:too_large, "backup"}}
      {:DOWN, ^ref, :process, ^pid, _} -> {:error, :bad_archive}
    end
  end

  # sobelow_skip ["DOS.Tar"]
  defp list(path) do
    with {:ok, table} <- :erl_tar.table(String.to_charlist(path), [:compressed, :verbose]),
         do: {:ok, for({name, :regular, size, _, _, _, _} <- table, do: {to_string(name), size})}
  end

  # A zip may name a file twice (3CX's do): once is enough.
  defp list_zip(path) do
    with {:ok, table} <- :zip.table(String.to_charlist(path)) do
      {:ok,
       for(
         {:zip_file, name, info, _, _, _} <- table,
         not String.ends_with?(to_string(name), "/"),
         uniq: true,
         do: {to_string(name), elem(info, 1)}
       )}
    end
  end

  @doc """
  The `wanted` entries (`[{name, size}]` from `entries/1`) read into `%{name => binary}`, or
  `{:error, {:too_large, name}}` (one file over 20 MB; `"backup"` for over 150 MB in all).
  """
  def read(path, wanted) do
    names = Enum.map(wanted, fn {n, _} -> String.to_charlist(n) end)

    with :ok <- sizes(wanted),
         {:ok, files} <- extract(String.to_charlist(path), names, zip?(path)) do
      {:ok, Map.new(files, fn {n, bin} -> {to_string(n), bin} end)}
    end
  end

  # Only chosen entries are read, into memory (nothing is written), after their sizes.
  # sobelow_skip ["DOS.Tar"]
  defp extract(path, names, false),
    do: :erl_tar.extract(path, [:compressed, :memory, {:files, names}])

  # A zip only claims its sizes: the memory limit holds when they are false.
  # sobelow_skip ["DOS.Zip"]
  defp extract(path, names, true),
    do: limited(512, fn -> :zip.extract(path, [:memory, {:file_list, names}]) end)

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
