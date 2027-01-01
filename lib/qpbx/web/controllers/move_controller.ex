defmodule QPBX.Web.MoveController do
  @moduledoc """
  `POST /move/buckets`, `/rows`, `/files` and `/late`: what the cell that a company goes to asks the one it leaves (`QPBX.Moves.answer/3`).
  It shows its certificate, which nginx gives in `X-Cell-Certificate` for these paths only; everyone else gets 404.
  `GET /.well-known/acme-challenge/<token>`: a certificate authority's question about a company that goes to another cell is sent on there.
  """
  use QPBX.Web, :controller
  alias QPBX.{Core, Directory, Moves}
  alias QPBX.Web.RealIP

  # At the slowest pace nginx takes a piece in far less than the 30 seconds the web server waits.
  @piece 1_000_000

  def answer(conn, %{"question" => question} = params) do
    with true <- RealIP.loopback?(get_peer_data(conn).address),
         [certificate] <- get_req_header(conn, "x-cell-certificate"),
         {:ok, fingerprint} <- Directory.signed_fingerprint(certificate),
         {:ok, answer} <- Moves.answer(fingerprint, question, params) do
      send_paced(conn, Jason.encode!(answer))
    else
      {:error, :other_release} -> refuse(conn, 409, "other_release")
      {:error, :invalid_request} -> refuse(conn, 422, "invalid_request")
      {:error, :storage} -> refuse(conn, 503, "storage")
      _ -> refuse(conn, 404, "not_found")
    end
  end

  def challenge(conn, %{"token" => token}) do
    case Moves.challenge_url(conn.host, token) do
      nil -> send_resp(conn, 404, "")
      url -> redirect(conn, external: url)
    end
  end

  defp send_paced(conn, body) do
    # nginx's own: bytes a second to the other cell.
    rate = Core.platform_limits().move_mbit_per_second * 125_000

    conn =
      conn
      |> put_resp_content_type("application/json")
      |> put_resp_header("x-accel-limit-rate", to_string(rate))
      |> send_chunked(200)

    send_pieces(conn, body)
  end

  defp send_pieces(conn, <<piece::binary-size(@piece), rest::binary>>) do
    case chunk(conn, piece) do
      {:ok, conn} -> send_pieces(conn, rest)
      {:error, _} -> conn
    end
  end

  defp send_pieces(conn, last) do
    case chunk(conn, last) do
      {:ok, conn} -> conn
      {:error, _} -> conn
    end
  end

  defp refuse(conn, status, error), do: conn |> put_status(status) |> json(%{error: error})
end
