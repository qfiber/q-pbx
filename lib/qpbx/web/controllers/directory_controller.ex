defmodule QPBX.Web.DirectoryController do
  @moduledoc """
  What the cells ask of the directory (`QPBX.Directory`): joining with a token, and with their
  certificate a heartbeat and the changes of their names (`QPBX.Directory.Index`). nginx ends
  TLS, so the client has shown it holds the certificate's key, and gives the certificate in
  `X-Cell-Certificate`, always overwriting the client's.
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

  # The cell is the certificate's, whatever the body says.
  def reserve(conn, params),
    do: answer(conn, Directory.reserve_names(cell(conn), params["entries"], params["ticket"]))

  def replace(conn, params) do
    last = params["last"] == true
    entries = params["entries"]
    answer(conn, Directory.replace_names(cell(conn), entries, params["ticket"], last))
  end

  def release(conn, params) do
    answer(conn, Directory.release_names(cell(conn), params["entries"], params["ticket"]))
  end

  defp answer(conn, :ok), do: json(conn, %{})
  defp answer(conn, {:ok, reply}), do: json(conn, reply)
  defp answer(conn, {:error, :unknown_cell}), do: refuse(conn, 401, "unknown_cell")
  defp answer(conn, {:error, :busy}), do: refuse(conn, 429, "busy")
  defp answer(conn, {:error, :too_many_names}), do: refuse(conn, 409, "too_many_names")
  defp answer(conn, {:error, :too_many_taken}), do: refuse(conn, 429, "too_many_taken")
  defp answer(conn, {:error, :invalid_request}), do: refuse(conn, 422, "invalid_request")

  defp cell(conn), do: conn.assigns.cell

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
         [certificate] <- get_req_header(conn, "x-cell-certificate"),
         {:ok, cell} <- Directory.cell_seen(certificate) do
      assign(conn, :cell, cell)
    else
      _ -> refuse(conn, 401, "unknown_cell")
    end
  end

  defp refuse(conn, status, error),
    do: conn |> put_status(status) |> json(%{error: error}) |> halt()
end
