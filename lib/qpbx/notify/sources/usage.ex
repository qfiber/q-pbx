defmodule QPBX.Notify.Sources.Usage do
  @moduledoc """
  Usage alerts (for `QPBX.Notify.Sources.actions/1`): thresholds (`UsageThresholdReached`),
  limits reached (`LimitReached`), the monthly summary (`UsageSummary`).
  """
  use Gettext, backend: QPBX.Notify.Gettext
  alias QPBX.Events.{LimitReached, UsageSummary, UsageThresholdReached}
  alias QPBX.Notify.AlertText

  @doc "The alerts a usage event calls for."
  def actions(%UsageThresholdReached{} = u) do
    left = tenths(max(u.allowed - u.used, 0))

    severity =
      cond do
        u.percent >= 100 -> "critical"
        u.percent >= 90 -> "warning"
        true -> "info"
      end

    tail =
      cond do
        u.percent >= 100 ->
          [{used_up(u.limit), %{date: u.period_end}}]

        u.run_out ->
          [
            {left(u.limit), %{left: left, date: u.period_end}},
            {dgettext_noop("alerts", "At this month's rate they run out on %{date}."),
             %{date: u.run_out}}
          ]

        true ->
          [{left(u.limit), %{left: left, date: u.period_end}}]
      end

    [
      {:raise,
       AlertText.put(
         %{
           kind: "usage_threshold",
           key: "usage:#{u.limit}:#{u.period_end}:#{u.percent}",
           tenant_id: u.tenant_id,
           severity: severity,
           data: Map.take(u, [:limit, :percent, :used, :allowed, :period_end, :run_out])
         },
         {title(u.limit), %{percent: u.percent}},
         [{used(u.limit), %{used: u.used, allowed: u.allowed, percent: u.percent}} | tail]
       )}
    ]
  end

  def actions(%UsageSummary{} = u) do
    lines =
      for {dir, t} <- Enum.sort(u.totals),
          do:
            {dgettext_noop(
               "alerts",
               "%{direction}: %{calls} calls, %{answered} answered, %{minutes} minutes."
             ), %{direction: dir, calls: t.calls, answered: t.answered, minutes: t.minutes}}

    [
      {:raise,
       AlertText.put(
         %{
           kind: "usage_summary",
           key: "summary:#{u.month}",
           tenant_id: u.tenant_id,
           data: %{month: u.month}
         },
         {dgettext_noop("alerts", "Usage for %{month}"), %{month: u.month}},
         lines
       )}
    ]
  end

  def actions(%LimitReached{} = l),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "limit_reached",
           key: "limit:#{l.limit}:#{Date.utc_today()}",
           tenant_id: l.tenant_id,
           data: %{limit: l.limit}
         },
         {dgettext_noop("alerts", "Limit reached: %{limit}"), %{limit: l.limit}},
         {dgettext_noop("alerts", "A call was refused: %{detail}."),
          %{detail: l.detail || l.limit}}
       )}
    ]

  def actions(_), do: []

  # What each limit's alert says: the Reach calls of the month, else the outbound minutes.
  defp title("reach_calls_per_month"),
    do: dgettext_noop("alerts", "%{percent}% of Reach calls used")

  defp title(_), do: dgettext_noop("alerts", "%{percent}% of outbound minutes used")

  defp used("reach_calls_per_month"),
    do:
      dgettext_noop("alerts", "%{used} of %{allowed} Reach calls used this month (%{percent}%).")

  defp used(_),
    do:
      dgettext_noop(
        "alerts",
        "%{used} of %{allowed} outbound minutes used this month (%{percent}%)."
      )

  defp left("reach_calls_per_month"),
    do: dgettext_noop("alerts", "%{left} Reach calls are left until %{date}.")

  defp left(_), do: dgettext_noop("alerts", "%{left} minutes are left until %{date}.")

  defp used_up("reach_calls_per_month"),
    do:
      dgettext_noop(
        "alerts",
        "Reach calls are refused until the period ends on %{date}, as the plan says."
      )

  defp used_up(_),
    do:
      dgettext_noop(
        "alerts",
        "Outbound calls are refused until the period ends on %{date}, as the plan says; emergency numbers still work."
      )

  # A number of minutes to a tenth; whole numbers without ".0".
  defp tenths(v) do
    m = Float.round(v / 1, 1)
    if m == trunc(m), do: trunc(m), else: m
  end
end
