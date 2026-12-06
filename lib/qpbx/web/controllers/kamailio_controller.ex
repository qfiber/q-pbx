defmodule QPBX.Web.KamailioController do
  @moduledoc """
  Kamailio's registration reports (`POST /internal/kamailio/registration`, JSON). Only from
  this server (loopback, not through nginx) or a cell's edge (its address inside the cell), and
  with the shared secret in `X-QPBX-Secret`. The sender is the edge that holds the phone. Always
  answers quickly: Kamailio sends these without waiting.
  """
  use QPBX.Web, :controller

  def registration(conn, params) do
    if edge?(conn) and authorized?(conn) do
      edge = conn.remote_ip |> :inet.ntoa() |> to_string()

      case QPBX.Edge.registration_report(Map.put(params, "edge", edge)) do
        :ok -> send_resp(conn, 204, "")
        {:error, _} -> send_resp(conn, 422, "")
      end
    else
      send_resp(conn, 403, "")
    end
  end

  defp edge?(%{remote_ip: {127, _, _, _}}), do: true
  defp edge?(%{remote_ip: {0, 0, 0, 0, 0, 0, 0, 1}}), do: true

  defp edge?(%{remote_ip: ip}),
    do: to_string(:inet.ntoa(ip)) in (QPBX.Edge.config()[:cell_ips] || [])

  defp authorized?(conn) do
    expected = QPBX.Edge.event_secret()

    with true <- is_binary(expected) and byte_size(expected) >= 16,
         [given] <- get_req_header(conn, "x-qpbx-secret") do
      Plug.Crypto.secure_compare(given, expected)
    else
      _ -> false
    end
  end
end
