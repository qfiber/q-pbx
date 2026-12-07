defmodule QPBX.Test.FakeSftp do
  @moduledoc """
  A remote media server's files for tests: registered as `QPBX.Telephony.Media.Sftp` would be
  for `host`, answering its operations from a map of path => {data, mtime}. `writes/1` counts
  the writes.
  """
  use Boundary, top_level?: true, check: [in: false, out: false]
  use GenServer

  def start(host, files \\ %{}) do
    name = {:via, Registry, {QPBX.Telephony.Media.Servers, host}}
    {:ok, pid} = GenServer.start(__MODULE__, files, name: name)
    ExUnit.Callbacks.on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    pid
  end

  def files(pid), do: GenServer.call(pid, :files)
  def writes(pid), do: GenServer.call(pid, :writes)

  @impl true
  def init(files), do: {:ok, %{files: files, writes: 0}}

  @impl true
  def handle_call(:files, _from, s), do: {:reply, s.files, s}
  def handle_call(:writes, _from, s), do: {:reply, s.writes, s}

  def handle_call({:write, path, data}, _from, s),
    do:
      {:reply, :ok,
       %{s | files: Map.put(s.files, path, {data, System.os_time(:second)}), writes: s.writes + 1}}

  def handle_call({:read, path}, _from, s), do: {:reply, fetch(s, path, & &1), s}

  def handle_call({:stat, path}, _from, s),
    do: {:reply, fetch(s, path, &%{size: byte_size(&1)}), s}

  def handle_call({:delete, path}, _from, s),
    do: {:reply, :ok, %{s | files: Map.delete(s.files, path)}}

  def handle_call({:rename, from, to}, _from, s) do
    {file, files} = Map.pop(s.files, from)
    {:reply, :ok, %{s | files: Map.put(files, to, file)}}
  end

  def handle_call({:mkdir, _dir}, _from, s), do: {:reply, :ok, s}

  def handle_call({:list, dir}, _from, s) do
    entries =
      for {path, {_data, mtime}} <- s.files,
          Path.dirname(path) == dir,
          do: {Path.basename(path), mtime}

    {:reply, {:ok, entries}, s}
  end

  @impl true
  def handle_cast(op, s), do: {:noreply, elem(handle_call(op, nil, s), 2)}

  defp fetch(s, path, fun) do
    case s.files[path] do
      {data, _} -> {:ok, fun.(data)}
      nil -> {:error, :no_such_file}
    end
  end
end
