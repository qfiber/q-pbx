defmodule QPBX.Telephony.Media.Sftp do
  @moduledoc """
  Files on another media server over SFTP (OTP's client), one process per server holding one
  connection and channel, opened when first needed and again after a failure. The account
  `qpbx-files` there accepts the app servers' key only from their addresses and only to run
  `sftp-server`, in the group that shares FreeSWITCH's media folder and CDR spool. Key and known
  hosts in `ssh_dir` (`/etc/qpbx/fwd-ssh`, the firewall relay's: written by Ansible).
  """
  use GenServer
  require Logger

  @registry QPBX.Telephony.Media.Servers
  @timeout 10_000

  def child_spec(host), do: %{id: {__MODULE__, host}, start: {__MODULE__, :start_link, [host]}}

  def start_link(host),
    do: GenServer.start_link(__MODULE__, host, name: {:via, Registry, {@registry, host}})

  @doc "Runs `op` on `host`: `{:read, path}`, `{:write, path, data}`, `{:delete, path}`, `{:list, dir}`, `{:rename, from, to}`, `{:mkdir, dir}`."
  def call(host, op) do
    GenServer.call({:via, Registry, {@registry, host}}, op, 3 * @timeout)
  catch
    :exit, reason -> {:error, {:sftp, reason}}
  end

  @doc "Runs `op` without waiting (a clean-up)."
  def cast(host, op), do: GenServer.cast({:via, Registry, {@registry, host}}, op)

  @impl true
  def init(host), do: {:ok, %{host: host, conn: nil, ch: nil}}

  @impl true
  def handle_call(op, _from, s) do
    {reply, s} = run(op, s)
    {:reply, reply, s}
  end

  @impl true
  def handle_cast(op, s), do: {:noreply, elem(run(op, s), 1)}

  @impl true
  def handle_info({:EXIT, _, _}, s), do: {:noreply, close(s)}
  def handle_info(_msg, s), do: {:noreply, s}

  # One retry on a fresh connection: the last one may have gone away while idle.
  defp run(op, s) do
    with {:ok, s} <- open(s),
         {:ok, reply} <- attempt(op, s) do
      {reply, s}
    else
      _ ->
        s = close(s)

        case open(s) do
          {:ok, s} -> {result(attempt(op, s)), s}
          {:error, reason} -> {{:error, {:sftp, reason}}, s}
        end
    end
  end

  defp result({:ok, reply}), do: reply
  defp result(error), do: error

  # `{:ok, reply}` when the channel answered (the reply may be a file error); else the channel
  # failed and is reopened.
  defp attempt(op, %{ch: ch}) do
    reply = sftp(op, ch)

    case reply do
      {:error, reason} when reason in [:closed, :timeout, :einval] -> {:error, reason}
      _ -> {:ok, reply}
    end
  catch
    :exit, reason -> {:error, reason}
  end

  defp sftp({:read, path}, ch), do: :ssh_sftp.read_file(ch, c(path), @timeout)
  defp sftp({:write, path, data}, ch), do: :ssh_sftp.write_file(ch, c(path), data, @timeout)

  defp sftp({:stat, path}, ch) do
    with {:ok, info} <- :ssh_sftp.read_file_info(ch, c(path), @timeout),
         do: {:ok, %{size: elem(info, 1)}}
  end

  defp sftp({:delete, path}, ch), do: :ssh_sftp.delete(ch, c(path), @timeout)
  defp sftp({:rename, from, to}, ch), do: :ssh_sftp.rename(ch, c(from), c(to), @timeout)

  defp sftp({:mkdir, dir}, ch) do
    case :ssh_sftp.make_dir(ch, c(dir), @timeout) do
      {:error, :file_already_exists} -> :ok
      other -> other
    end
  end

  defp sftp({:list, dir}, ch) do
    with {:ok, names} <- :ssh_sftp.list_dir(ch, c(dir), @timeout) do
      entries =
        for n <- names,
            {:ok, info} <- [
              :ssh_sftp.read_file_info(ch, c(Path.join(dir, to_string(n))), @timeout)
            ],
            elem(info, 2) == :regular,
            do: {to_string(n), posix(elem(info, 5))}

      {:ok, entries}
    end
  end

  # file_info: {file_info, size, type, access, atime, mtime, ...}; mtime as local time.
  defp posix(datetime) do
    [utc | _] = :calendar.local_time_to_universal_time_dst(datetime)
    :calendar.datetime_to_gregorian_seconds(utc) - 62_167_219_200
  end

  defp c(path), do: String.to_charlist(path)

  defp open(%{ch: ch} = s) when ch != nil, do: {:ok, s}

  defp open(s) do
    dir = Application.get_env(:qpbx, QPBX.Telephony.Media, [])[:ssh_dir] || "/etc/qpbx/fwd-ssh"

    with {:ok, conn} <-
           :ssh.connect(
             String.to_charlist(s.host),
             22,
             [
               user: ~c"qpbx-files",
               user_dir: String.to_charlist(dir),
               auth_methods: ~c"publickey",
               silently_accept_hosts: false,
               save_accepted_host: false,
               user_interaction: false,
               quiet_mode: true
             ],
             @timeout
           ),
         {:ok, ch} <- channel(conn) do
      {:ok, %{s | conn: conn, ch: ch}}
    else
      {:error, reason} ->
        Logger.warning("media #{s.host}: sftp failed (#{inspect(reason)})")
        {:error, reason}
    end
  end

  defp channel(conn) do
    case :ssh_sftp.start_channel(conn, timeout: @timeout) do
      {:ok, ch} ->
        {:ok, ch}

      error ->
        _ = :ssh.close(conn)
        error
    end
  end

  defp close(%{conn: nil} = s), do: s

  defp close(s) do
    _ = :ssh.close(s.conn)
    %{s | conn: nil, ch: nil}
  end
end
