defmodule QPBX.Web.HistoryController do
  @moduledoc """
  One CSV of calls and faxes together, oldest first (tenant admins in the portal; the API's
  `GET /v1/history/export`): a row per call (its a-leg) and per fax, received or sent. Sent
  faxes have no call record of their own, so this is the one list holding everything.
  Filters: `from` and `to` (days in the tenant's time zone).
  """
  use QPBX.Web, :controller
  alias QPBX.Core.User
  alias QPBX.Web.CallsController

  @header ~w(time type direction from to duration pages result id)

  def export(conn, params) do
    if User.role(conn.assigns.current_account) == "tenant_admin" do
      send_csv(
        conn,
        conn.assigns.current_scope,
        params,
        conn.assigns.current_account.tenant.timezone
      )
    else
      conn |> put_status(404) |> text("Not found")
    end
  end

  @doc "Streams the scope's calls and faxes between the days `from` and `to` as one CSV."
  def send_csv(conn, scope, params, tz) do
    days = Map.take(params, ~w(from to))

    faxes =
      scope
      |> QPBX.Fax.list(:tenant, fax_range(days, tz), limit: 1_000_000)
      |> Enum.reverse()

    conn =
      conn
      |> put_resp_content_type("text/csv")
      |> put_resp_header("content-disposition", ~s(attachment; filename="calls-and-faxes.csv"))
      |> put_resp_header("cache-control", "private, no-store")
      |> send_chunked(200)

    {:ok, conn} = chunk(conn, line(@header))

    QPBX.Telephony.stream_cdrs(scope, days, tz, fn calls ->
      {conn, rest} =
        calls
        |> Stream.filter(&(&1.leg == "a"))
        |> Enum.reduce_while({conn, faxes}, &send_call/2)

      conn |> send_rows(Enum.map(rest, &fax_row/1)) |> elem(1)
    end)
  end

  # A call, after the faxes up to its start (both lists are oldest first).
  defp send_call(c, {conn, faxes}) do
    {before, later} =
      Enum.split_while(faxes, &(DateTime.compare(&1.received_at, c.started_at) != :gt))

    case send_rows(conn, Enum.map(before, &fax_row/1) ++ [call_row(c)]) do
      {:ok, conn} -> {:cont, {conn, later}}
      {:error, conn} -> {:halt, {conn, []}}
    end
  end

  # {:ok, conn}, or {:error, conn} once the client has gone.
  defp send_rows(conn, rows) do
    Enum.reduce_while(rows, {:ok, conn}, fn row, {:ok, conn} ->
      case chunk(conn, line(row)) do
        {:ok, conn} -> {:cont, {:ok, conn}}
        {:error, _} -> {:halt, {:error, conn}}
      end
    end)
  end

  defp call_row(c) do
    [
      c.started_at,
      "call",
      c.direction,
      c.caller_number,
      c.destination,
      c.duration,
      nil,
      c.disposition,
      c.call_uuid
    ]
  end

  defp fax_row(%{direction: "in"} = f),
    do: [
      f.received_at,
      "fax",
      "in",
      f.remote_number,
      f.local_number,
      f.duration,
      f.pages,
      f.status,
      f.id
    ]

  defp fax_row(f),
    do: [
      f.received_at,
      "fax",
      "out",
      f.local_number,
      f.remote_number,
      f.duration,
      f.pages,
      f.status,
      f.id
    ]

  defp line(cells),
    do: Enum.map_join(cells, ",", &(&1 |> value() |> CallsController.cell())) <> "\r\n"

  defp value(nil), do: ""
  defp value(%DateTime{} = d), do: DateTime.to_iso8601(d)
  defp value(v), do: to_string(v)

  # The same days as the calls: from the first day's midnight to the last day's end, local time.
  defp fax_range(days, tz) do
    %{"after" => midnight(days["from"], 0, tz), "before" => midnight(days["to"], 1, tz)}
  end

  defp midnight(day, add, tz) do
    with s when is_binary(s) <- day,
         {:ok, d} <- Date.from_iso8601(s),
         {:ok, dt} <- DateTime.new(Date.add(d, add), ~T[00:00:00], tz) do
      dt
    else
      {:ambiguous, first, _} -> first
      {:gap, _, after_gap} -> after_gap
      _ -> nil
    end
  end
end
