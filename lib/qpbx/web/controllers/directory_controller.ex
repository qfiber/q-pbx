defmodule QPBX.Web.DirectoryController do
  @moduledoc """
  What the cells ask of the directory (`QPBX.Directory`): joining with a token, and with their
  certificate a heartbeat. nginx ends TLS, checks the certificate against the directory's
  authority and gives its fingerprint in `X-Cell-Fingerprint`, always overwriting the client's.
  On an installation that is no directory these routes do not exist.
  """
  use QPBX.Web, :controller
  alias QPBX.Directory
  alias QPBX.Web.RealIP

  plug :directory_only
  plug :authenticate_cell when action != :join

  def join(conn, params) do
    with {:ok, request} <- Base.decode64(to_string_or_empty(params["request"])),
         {:ok, certificate, authority} <- Directory.accept_cell(params["token"], request) do
      json(conn, %{
        certificate: Base.encode64(certificate),
        authority: Base.encode64(authority)
      })
    else
      {:error, :invalid_token} -> refuse(conn, 401, "invalid_token")
      _ -> refuse(conn, 422, "invalid_request")
    end
  end

  def heartbeat(conn, _params), do: json(conn, %{time: DateTime.utc_now()})

  defp to_string_or_empty(text) when is_binary(text), do: text
  defp to_string_or_empty(_), do: ""

  defp directory_only(conn, _) do
    if Directory.enabled?(),
      do: conn,
      else: raise(Phoenix.Router.NoRouteError, conn: conn, router: QPBX.Web.Router)
  end

  # The connection's own peer: `remote_ip` is already the client's (`RealIP`).
  defp authenticate_cell(conn, _) do
    with true <- RealIP.loopback?(get_peer_data(conn).address),
         [fingerprint] <- get_req_header(conn, "x-cell-fingerprint"),
         :ok <- Directory.cell_seen(String.downcase(fingerprint)) do
      conn
    else
      _ -> refuse(conn, 401, "unknown_cell")
    end
  end

  defp refuse(conn, status, error),
    do: conn |> put_status(status) |> json(%{error: error}) |> halt()
end
