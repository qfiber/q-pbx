defmodule QPBX.Web.CallReportsController do
  @moduledoc """
  The call reports as CSV (tenant admins): `part` is days, numbers, extensions or ring_groups.
  Filters as on the page.
  """
  use QPBX.Web, :controller
  alias QPBX.Web.CSV

  @columns %{
    "days" => ~w(day answered missed outgoing)a,
    "numbers" => ~w(number calls answered missed talk_seconds)a,
    "extensions" => ~w(number name answered missed placed talk_seconds)a,
    "ring_groups" => ~w(name calls answered missed)a
  }

  def export(conn, params) do
    with "tenant_admin" <- QPBX.Core.User.role(conn.assigns.current_account),
         [_ | _] = columns <- @columns[params["part"]],
         {:ok, report} <- QPBX.Telephony.call_report(conn.assigns.current_scope, params) do
      rows = for r <- rows(params["part"], report), do: Enum.map(columns, &r[&1])
      CSV.send_report(conn, {"calls-#{params["part"]}", [columns | rows]}, report)
    else
      _ -> conn |> put_status(404) |> text("Not found")
    end
  end

  defp rows("days", report), do: report.days
  defp rows("numbers", report), do: report.numbers
  defp rows("extensions", report), do: report.extensions
  defp rows("ring_groups", report), do: report.ring_groups
end
