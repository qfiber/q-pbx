defmodule QPBX.Firewall.Helper.Remote do
  @moduledoc """
  Another server's `qpbx-fwd`, over SSH (OTP's client): the account `qpbx-relay` there accepts
  this server's key only from the app servers' addresses, and only to run `qpbx-fwd -relay`,
  which passes one request line to its helper and the reply back. One connection per
  reconcile, one channel per set. Key and known hosts in `ssh_dir` (`/etc/qpbx/fwd-ssh`, written
  by Ansible): the server's host key must be known.
  """
  alias QPBX.Firewall.Helper

  @timeout 10_000

  @doc "Replaces each set on `host`; one result per request (all failed when it cannot connect)."
  def replace_all(host, requests) do
    case connect(host) do
      {:ok, conn} ->
        try do
          for r <- requests, do: {elem(r, 0), request(conn, r)}
        after
          :ssh.close(conn)
        end

      {:error, reason} ->
        for r <- requests, do: {elem(r, 0), {:error, {:ssh, reason}}}
    end
  end

  defp connect(host) do
    dir = Application.get_env(:qpbx, QPBX.Firewall, [])[:ssh_dir] || "/etc/qpbx/fwd-ssh"

    :ssh.connect(
      String.to_charlist(host),
      22,
      [
        user: ~c"qpbx-relay",
        user_dir: String.to_charlist(dir),
        auth_methods: ~c"publickey",
        silently_accept_hosts: false,
        save_accepted_host: false,
        user_interaction: false,
        quiet_mode: true
      ],
      @timeout
    )
  end

  # The forced command ignores what we ask to run.
  defp request(conn, r) do
    with {:ok, ch} <- :ssh_connection.session_channel(conn, @timeout),
         :success <- :ssh_connection.exec(conn, ch, ~c"relay", @timeout),
         :ok <- :ssh_connection.send(conn, ch, Helper.line(r), @timeout),
         :ok <- :ssh_connection.send_eof(conn, ch) do
      conn |> collect(ch, "") |> Helper.reply()
    else
      {:error, reason} -> {:error, {:ssh, reason}}
      other -> {:error, {:ssh, other}}
    end
  end

  defp collect(conn, ch, acc) do
    receive do
      {:ssh_cm, ^conn, {:data, ^ch, 0, data}} -> collect(conn, ch, acc <> data)
      {:ssh_cm, ^conn, {:closed, ^ch}} -> acc
      {:ssh_cm, ^conn, _other} -> collect(conn, ch, acc)
    after
      @timeout -> acc
    end
  end
end
