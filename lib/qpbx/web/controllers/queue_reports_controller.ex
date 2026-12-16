defmodule QPBX.Web.QueueReportsController do
  @moduledoc """
  The queue reports as CSV (tenant admins): `part=queues`, a row per queue, or `part=agents`, a
  row per agent with a column of seconds per pause reason. Filters as on the page.
  """
  use QPBX.Web, :controller
  alias QPBX.Core
  alias QPBX.Web.CSV

  @queue ~w(name calls answered in_time target_seconds abandoned overflow average_answer_seconds
            average_abandon_seconds longest_wait_seconds callback_requested callback_answered
            callback_failed)a
  @agent ~w(number name taken talk_seconds wrapup_seconds missed paused_seconds)a

  def export(conn, params) do
    with "tenant_admin" <- Core.User.role(conn.assigns.current_account),
         {:ok, report} <- QPBX.Telephony.queue_report(conn.assigns.current_scope, params),
         {_, _} = file <- rows(params["part"], report) do
      CSV.send_report(conn, file, report)
    else
      _ -> conn |> put_status(404) |> text("Not found")
    end
  end

  defp rows("queues", report),
    do: {"queues", [@queue | Enum.map(report.queues, fn q -> Enum.map(@queue, &q[&1]) end)]}

  defp rows("agents", report) do
    reasons = Core.agent_pause_reasons() ++ [nil]
    header = @agent ++ Enum.map(reasons, &"paused_#{&1 || "no_reason"}_seconds")

    rows =
      for a <- report.agents do
        seconds = Map.new(a.pauses, &{&1.reason, &1.seconds})
        Enum.map(@agent, &a[&1]) ++ Enum.map(reasons, &Map.get(seconds, &1, 0))
      end

    {"agents", [header | rows]}
  end

  defp rows(_, _), do: nil
end
