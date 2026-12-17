defmodule QPBX.Core.CellSSH do
  @moduledoc """
  Another server of the cell over SSH (OTP's client), as an account that accepts the app
  servers' key only from their addresses and only for one fixed command. Key and host keys are in
  `/etc/qpbx/fwd-ssh` (written by Ansible); a host key that is not known there is refused.
  """
  @dir ~c"/etc/qpbx/fwd-ssh"
  @timeout 10_000

  @doc "Connects to `host` as `user`; close it with `:ssh.close/1`."
  @spec connect(String.t(), String.t()) :: {:ok, :ssh.connection_ref()} | {:error, term()}
  def connect(host, user) do
    :ssh.connect(
      String.to_charlist(host),
      22,
      [
        user: String.to_charlist(user),
        user_dir: @dir,
        auth_methods: ~c"publickey",
        silently_accept_hosts: false,
        save_accepted_host: false,
        user_interaction: false,
        quiet_mode: true
      ],
      @timeout
    )
  end

  @doc "Gives the account's command `input` and returns what it prints."
  @spec request(:ssh.connection_ref(), iodata()) :: {:ok, binary()} | {:error, term()}
  def request(conn, input) do
    # The forced command ignores what we ask to run.
    with {:ok, ch} <- :ssh_connection.session_channel(conn, @timeout),
         :success <- :ssh_connection.exec(conn, ch, ~c"relay", @timeout),
         :ok <- :ssh_connection.send(conn, ch, input, @timeout),
         :ok <- :ssh_connection.send_eof(conn, ch) do
      {:ok, collect(conn, ch, "")}
    else
      {:error, reason} -> {:error, reason}
      other -> {:error, other}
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
