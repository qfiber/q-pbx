defmodule QPBX.Web.CallsController do
  @moduledoc "CSV export of the tenant's call records (tenant admins), streamed in chunks."
  use QPBX.Web, :controller
  alias QPBX.Core.User
  alias QPBX.Web.CSV

  @header ~w(started_at answered_at ended_at direction leg caller_number caller_name destination
             disposition hangup_cause note duration billsec call_uuid)a

  def export(conn, params) do
    if User.role(conn.assigns.current_account) == "tenant_admin" do
      filters = Map.take(params, ~w(from to number direction disposition leg problems))

      send_csv(
        conn,
        conn.assigns.current_scope,
        filters,
        conn.assigns.current_account.tenant.timezone
      )
    else
      conn |> put_status(404) |> text("Not found")
    end
  end

  @doc "Streams the scope's matching call records as CSV (the portal and the API)."
  def send_csv(conn, scope, filters, tz) do
    conn =
      conn
      |> put_resp_content_type("text/csv")
      |> put_resp_header("content-disposition", ~s(attachment; filename="calls.csv"))
      |> put_resp_header("cache-control", "private, no-store")
      |> send_chunked(200)

    {:ok, conn} = chunk(conn, CSV.line(@header))
    QPBX.Telephony.stream_cdrs(scope, filters, tz, &send_rows(conn, &1))
  end

  defp send_rows(conn, stream) do
    Enum.reduce_while(stream, conn, fn c, conn ->
      case chunk(conn, CSV.line(Enum.map(@header, &Map.get(c, &1)))) do
        {:ok, conn} -> {:cont, conn}
        {:error, _} -> {:halt, conn}
      end
    end)
  end
end
