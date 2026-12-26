defmodule QPBX.Notify.Sources.Usage do
  @moduledoc """
  Usage alerts (for `QPBX.Notify.Sources.actions/1`): thresholds (`UsageThresholdReached`),
  limits reached (`LimitReached`), the monthly summary (`UsageSummary`), recording storage
  (`RecordingStorageChecked`: nearly full and full are two alerts, so the second is told too).
  """
  use Gettext, backend: QPBX.Notify.Gettext
  alias QPBX.Core.DateStyle
  alias QPBX.Events.{LimitReached, RecordingStorageChecked, UsageSummary, UsageThresholdReached}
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
          [{used_up(u.limit), %{date: day(u.period_end, u)}}]

        u.run_out ->
          [
            {left(u.limit), %{left: left, date: day(u.period_end, u)}},
            {dgettext_noop("alerts", "At this month's rate they run out on %{date}."),
             %{date: day(u.run_out, u)}}
          ]

        true ->
          [{left(u.limit), %{left: left, date: day(u.period_end, u)}}]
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
         {dgettext_noop("alerts", "Usage for %{month}"), %{month: month(u)}},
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

  def actions(%RecordingStorageChecked{} = s), do: full(s) ++ near(s)

  def actions(_), do: []

  defp full(%{full: "yes"} = s),
    do: [
      storage_alert(
        s,
        "recording_storage_full",
        dgettext_noop("alerts", "Recording storage is full: %{name}"),
        dgettext_noop(
          "alerts",
          "Recordings take %{used} GB, %{over} GB more than the plan's %{allowed} GB."
        )
      )
    ]

  defp full(%{full: "no"} = s), do: [{:resolve, s.tenant_id, "recording_storage_full"}]
  defp full(_almost), do: []

  # Full says it all: not two alerts at once.
  defp near(%{near: "yes", full: full} = s) when full != "yes",
    do: [
      storage_alert(
        s,
        "recording_storage",
        dgettext_noop("alerts", "Recording storage is nearly full: %{name}"),
        dgettext_noop(
          "alerts",
          "Recordings take %{used} of the plan's %{allowed} GB; %{left} GB are left."
        )
      )
    ]

  defp near(%{near: "no"} = s), do: [{:resolve, s.tenant_id, "recording_storage"}]
  defp near(_), do: []

  defp storage_alert(s, kind, title, text) do
    data = %{
      used: gb(s.used_bytes),
      allowed: gb(s.limit_bytes),
      left: gb(max(s.limit_bytes - s.used_bytes, 0)),
      # Up: the recording that fills it is a few MB, and "0 GB more" says nothing.
      over: tenths(Float.ceil(s.over_bytes / 1_000_000_000, 1))
    }

    {:raise,
     AlertText.put(
       %{kind: kind, key: kind, tenant_id: s.tenant_id, data: data},
       {title, %{name: s.tenant_name}},
       [{text, data}, when_full(s)]
     )}
  end

  defp when_full(%{min_days: nil}),
    do: {dgettext_noop("alerts", "When it is full, the oldest recordings are removed."), %{}}

  defp when_full(%{min_days: days}),
    do:
      {dgettext_noop(
         "alerts",
         "When it is full, only recordings older than %{days} days are removed. Younger ones are kept and calls are still recorded, over the plan: more storage is needed."
       ), %{days: days}}

  defp gb(bytes), do: tenths(bytes / 1_000_000_000)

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

  # Dates as the company reads them.
  defp day(date, u), do: DateStyle.text(date, nil, :date, DateStyle.of(u.tenant_id))

  defp month(u),
    do:
      DateStyle.text(Date.from_iso8601!(u.month <> "-01"), nil, :month, DateStyle.of(u.tenant_id))

  # A number to a tenth; whole numbers without ".0".
  defp tenths(v) do
    m = Float.round(v / 1, 1)
    if m == trunc(m), do: trunc(m), else: m
  end
end
