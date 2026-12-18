defmodule QPBX.Telephony.Media do
  @moduledoc """
  The media servers (FreeSWITCH) this app drives, and the files it shares with them.

  A server is named by the host the app reaches it on (`config :qpbx, QPBX.Telephony.Media,
  hosts:`, `QPBX_MEDIA_HOSTS`; a single server: `127.0.0.1`). The app's own media server
  (`127.0.0.1` or `local:`) shares the media folder (`QPBX.Storage.temp_dir/0`, tmpfs) and the
  CDR spool on disk. Any other is reached over SFTP (`QPBX.Telephony.Media.Sftp`): the same
  folders, the same paths.

  The app writes and reads its own media folder as before; the transfer happens where the server
  is known. `push_refs/2`, before a command for a channel on another server, copies the files of
  the media folder the command names (once while unchanged); `pull/2` brings back a file
  FreeSWITCH wrote there (a recording, a voicemail, a fax) before the app reads it. When a call
  on a server ends, its copies of files the app has since deleted go too (a hold music file the
  app keeps stays); the servers' tmpfs also drops anything a day old.
  """
  use GenServer
  import Ecto.Query
  require Logger
  alias QPBX.Repo
  alias QPBX.Telephony.ESL.Connection
  alias QPBX.Telephony.Media.Sftp
  alias QPBX.Telephony.MediaServer

  @pushed :qpbx_media_pushed

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    :ets.new(@pushed, [:named_table, :public, :set])
    {:ok, nil}
  end

  @doc "Every media server's host."
  @spec hosts() :: [String.t()]
  def hosts, do: config()[:hosts] || ["127.0.0.1"]

  @doc "Whether `host` is this server (its folders are ours)."
  @spec local?(String.t()) :: boolean()
  def local?(host), do: host == "127.0.0.1" or host == config()[:local]

  @doc "The connected media server with the fewest channels, not drained, for a call the app starts."
  @spec pick() :: {:ok, String.t()} | {:error, :no_media_server}
  def pick do
    drained = Repo.all(from m in MediaServer, where: m.draining, select: m.host)

    case Connection.loads()
         |> Enum.reject(fn {host, _} -> host in drained end)
         |> Enum.min_by(fn {_host, n} -> n end, fn -> nil end) do
      {host, _} -> {:ok, host}
      nil -> {:error, :no_media_server}
    end
  end

  @doc """
  Makes the `media_servers` table (Kamailio's dispatcher set 0) the configured servers, keeping
  a server's drained state; the edges reload it. Run at start-up.
  """
  @spec sync() :: :ok
  def sync do
    now = DateTime.utc_now()
    hosts = hosts()

    Repo.transaction(fn ->
      Repo.delete_all(from m in MediaServer, where: m.host not in ^hosts)

      Repo.insert_all(
        MediaServer,
        Enum.map(hosts, &%{host: &1, inserted_at: now, updated_at: now}),
        on_conflict: :nothing
      )
    end)

    announce()
  end

  @doc """
  The media servers: whether each is drained, connected, and its channels in use (nil when not
  connected; a call between two phones is two).
  """
  @spec servers() :: [
          %{
            host: String.t(),
            draining: boolean(),
            connected: boolean(),
            channels: integer() | nil
          }
        ]
  def servers do
    drained = Repo.all(from m in MediaServer, where: m.draining, select: m.host)
    loads = Connection.loads()

    for h <- hosts(),
        do: %{
          host: h,
          draining: h in drained,
          connected: Map.has_key?(loads, h),
          channels: loads[h]
        }
  end

  @doc """
  Drains `host` (`true`: its calls go on, no new ones reach it from the edges or the app) or
  puts it back (`false`), audited as `actor`'s. The last server taking calls is not drained:
  new calls would have nowhere to go.
  """
  @spec drain(String.t(), boolean(), term()) ::
          :ok | {:error, :not_found | :last_active}
  def drain(host, draining?, actor) do
    others_active =
      Repo.exists?(from m in MediaServer, where: m.host != ^host and not m.draining)

    with true <- (not draining? or others_active) || {:error, :last_active},
         {1, _} <-
           Repo.update_all(from(m in MediaServer, where: m.host == ^host),
             set: [draining: draining?, updated_at: DateTime.utc_now()]
           ) do
      action = if draining?, do: "media_server.drain", else: "media_server.back"
      {:ok, _} = QPBX.Core.audit(actor, action, nil, %{host: host})
      announce()
    else
      {:error, _} = e -> e
      _ -> {:error, :not_found}
    end
  end

  defp announce do
    QPBX.Events.publish(%QPBX.Events.ConfigChanged{kind: "media_servers", at: DateTime.utc_now()})
  end

  @doc "Copies the media folder's files named in `text` to `host`."
  @spec push_refs(String.t(), String.t()) :: :ok | {:error, term()}
  def push_refs(host, text) do
    if local?(host), do: :ok, else: push_all(host, refs(text))
  end

  @doc "Brings back `path`, written by FreeSWITCH on `host`, into the app's media folder."
  @spec pull(String.t() | nil, String.t()) :: :ok | {:error, term()}
  def pull(host, path) do
    if host == nil or local?(host) do
      :ok
    else
      with {:ok, data} <- Sftp.call(host, {:read, path}),
           :ok <- write_local(path, data) do
        _ = Sftp.call(host, {:delete, path})
        :ok
      end
    end
  end

  @doc false
  # Called by the connection when a channel on `host` hangs up.
  def channel_ended(host) do
    if not local?(host) do
      for {{^host, path}, _size, _mtime} <- :ets.tab2list(@pushed), not File.exists?(path) do
        :ets.delete(@pushed, {host, path})
        Sftp.cast(host, {:delete, path})
      end
    end

    :ok
  end

  ## Files on a media server, for the CDR spool (local on disk, else SFTP).

  @doc "The files in `dir` on `host`: `[{name, mtime}]` (POSIX seconds)."
  # sobelow_skip ["Traversal.FileModule"]
  def list(host, dir) do
    if local?(host) do
      for n <- ls(dir),
          {:ok, %{mtime: m, type: :regular}} <- [stat(Path.join(dir, n))],
          do: {n, m}
    else
      case Sftp.call(host, {:list, dir}) do
        {:ok, entries} -> entries
        _ -> []
      end
    end
  end

  @doc "The size of `path` on `host` (-1: none); nil `host`: this server."
  # sobelow_skip ["Traversal.FileModule"]
  def size(host, path) do
    result =
      if host == nil or local?(host),
        do: File.stat(path),
        else: Sftp.call(host, {:stat, path})

    case result do
      {:ok, %{size: s}} -> s
      _ -> -1
    end
  end

  @doc """
  Waits until FreeSWITCH has finished writing `path` on `host` (its size stops changing; at
  most about 30 s): it encodes and closes a recording a little after the event about it.
  """
  def written(host, path, last \\ -1, tries \\ 60) do
    size = size(host, path)

    if tries == 0 or (size > 0 and size == last) do
      :ok
    else
      Process.sleep(500)
      written(host, path, size, tries - 1)
    end
  end

  @doc "The contents of `path` on `host`."
  # sobelow_skip ["Traversal.FileModule"]
  def read(host, path),
    do: if(local?(host), do: File.read(path), else: Sftp.call(host, {:read, path}))

  @doc "Deletes `path` on `host`."
  # sobelow_skip ["Traversal.FileModule"]
  def delete(host, path),
    do: if(local?(host), do: File.rm(path), else: Sftp.call(host, {:delete, path}))

  @doc "Moves `from` to `to` on `host` (the folder made if needed)."
  # sobelow_skip ["Traversal.FileModule"]
  def move(host, from, to) do
    if local?(host) do
      File.mkdir_p!(Path.dirname(to))
      File.rename(from, to)
    else
      _ = Sftp.call(host, {:mkdir, Path.dirname(to)})
      Sftp.call(host, {:rename, from, to})
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp stat(path), do: File.stat(path, time: :posix)

  # sobelow_skip ["Traversal.FileModule"]
  defp ls(dir) do
    case File.ls(dir) do
      {:ok, names} -> names
      _ -> []
    end
  end

  defp refs(text) do
    dir = Regex.escape(Path.expand(QPBX.Storage.temp_dir()))
    Regex.scan(~r{#{dir}/[A-Za-z0-9._-]+}, text) |> List.flatten() |> Enum.uniq()
  end

  defp push_all(host, paths) do
    Enum.reduce_while(paths, :ok, fn path, :ok ->
      case push(host, path) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  # sobelow_skip ["Traversal.FileModule"]
  # Paths come from refs/1: inside the media folder, plain names.
  defp push(host, path) do
    case stat(path) do
      {:ok, %{size: size, mtime: mtime}} ->
        if :ets.lookup(@pushed, {host, path}) == [{{host, path}, size, mtime}],
          do: :ok,
          else: copy(host, path, size, mtime)

      # A name that is not (or no longer) a file of ours: FreeSWITCH reports it if it matters.
      {:error, :enoent} ->
        :ok

      error ->
        error
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp copy(host, path, size, mtime) do
    with {:ok, data} <- File.read(path),
         :ok <- Sftp.call(host, {:write, path, data}) do
      :ets.insert(@pushed, {{host, path}, size, mtime})
      :ok
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp write_local(path, data) do
    File.mkdir_p!(Path.dirname(path))
    File.write(path, data)
  end

  defp config, do: Application.get_env(:qpbx, __MODULE__, [])
end
