defmodule QPBX.Firewall.Helper.Remote do
  @moduledoc """
  Another server's `qpbx-fwd`, over SSH (`QPBX.Core.CellSSH`): the account `qpbx-relay` there accepts
  this server's key only from the app servers' addresses, and only to run `qpbx-fwd -relay`,
  which passes one request line to its helper and the reply back. One connection per
  reconcile, one channel per set.
  """
  alias QPBX.Core.CellSSH
  alias QPBX.Firewall.Helper

  @doc "Replaces each set on `host`; one result per request (all failed when it cannot connect)."
  def replace_all(host, requests) do
    case CellSSH.connect(host, "qpbx-relay") do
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

  defp request(conn, r) do
    case CellSSH.request(conn, Helper.line(r)) do
      {:ok, line} -> Helper.reply(line)
      {:error, reason} -> {:error, {:ssh, reason}}
    end
  end
end
