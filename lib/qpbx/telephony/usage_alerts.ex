defmodule QPBX.Telephony.UsageAlerts do
  @moduledoc """
  Usage threshold alerts. After a carrier call's minutes are added, the tenant's outbound
  minutes this month are compared with `outbound_minutes_per_month`; after Reach calls are placed
  (`ReachPlacer`), their number with `reach_calls_per_month`: each threshold (the
  tenant's, else its plan's: 50, 80, 90, 100 % by default) crossed by this call publishes
  `UsageThresholdReached` once, so each fires once per month. The projected run-out date is
  the period's daily average carried forward.

  `Summary` (Oban cron, the 1st of each month) publishes `UsageSummary` for every tenant that
  called last month.
  """
  alias QPBX.Events
  alias QPBX.Events.UsageThresholdReached
  alias QPBX.Telephony.Usage

  @doc "Called after `seconds` were added for the tenant (snapshot from `QPBX.Telephony.Cache`)."
  def after_call(%{tenant: tenant} = snapshot, seconds, now \\ DateTime.utc_now()) do
    month =
      tenant.id
      |> Usage.used(tenant.timezone, now)
      |> Map.values()
      |> Enum.map(& &1.month)
      |> Enum.sum()

    crossed(snapshot, :outbound_minutes_per_month, month - seconds, month, 60, now)
  end

  @doc "Called after `new` Reach calls were placed, `month` of them this month (`QPBX.Reach`)."
  def after_reach(snapshot, new, month, now),
    do: crossed(snapshot, :reach_calls_per_month, month - new, month, 1, now)

  # `per`: what one of the limit is in what is counted (a minute, in seconds).
  defp crossed(%{tenant: tenant, limits: limits}, limit, before, used, per, now) do
    with allowed when is_integer(allowed) and allowed > 0 <- limits[limit] do
      thresholds = tenant.usage_thresholds || (tenant.plan && tenant.plan.usage_thresholds) || []

      for pct <- thresholds,
          before * 100 < pct * allowed * per,
          used * 100 >= pct * allowed * per do
        Events.publish(%UsageThresholdReached{
          tenant_id: tenant.id,
          limit: to_string(limit),
          percent: pct,
          used: tenths(used, per),
          allowed: allowed,
          period_end: period_end(now, tenant.timezone),
          run_out: run_out(used, allowed * per, now, tenant.timezone),
          at: now
        })
      end
    end

    :ok
  end

  # To a tenth (whole numbers stay whole).
  defp tenths(used, per) do
    m = Float.round(used / per, 1)
    if m == Float.round(m), do: trunc(m), else: m
  end

  defp local_date(now, tz) do
    case DateTime.shift_zone(now, tz) do
      {:ok, l} -> DateTime.to_date(l)
      _ -> DateTime.to_date(now)
    end
  end

  defp period_end(now, tz), do: now |> local_date(tz) |> Date.end_of_month()

  # At the average per day so far, the day the allowance runs out (nil when it does not this month).
  defp run_out(used, allowed, now, tz) do
    today = local_date(now, tz)
    per_day = used / today.day

    if per_day > 0 do
      day = Float.ceil(allowed / per_day) |> trunc() |> max(1)
      date = Date.add(Date.beginning_of_month(today), day - 1)
      if Date.compare(date, Date.end_of_month(today)) == :gt, do: nil, else: date
    end
  end

  defmodule Summary do
    @moduledoc "Oban worker (cron, the 1st of each month): last month's usage per tenant (`UsageSummary`)."
    use Oban.Worker, queue: :calls, max_attempts: 3
    import Ecto.Query
    alias QPBX.Events.UsageSummary
    alias QPBX.Repo

    @impl Oban.Worker
    def perform(_job) do
      today = Date.utc_today()
      last = today |> Date.beginning_of_month() |> Date.add(-1)
      from = Date.beginning_of_month(last)

      rows =
        Repo.all(
          from u in "usage_daily",
            where: u.day >= ^from and u.day <= ^last,
            group_by: [u.tenant_id, u.direction],
            select: {u.tenant_id, u.direction, sum(u.calls), sum(u.answered), sum(u.seconds)}
        )

      for {tid, list} <- Enum.group_by(rows, &elem(&1, 0)) do
        totals =
          Map.new(list, fn {_, dir, calls, answered, secs} ->
            {dir, %{calls: calls, answered: answered, minutes: div(secs || 0, 60)}}
          end)

        QPBX.Events.publish(%UsageSummary{
          tenant_id: Ecto.UUID.load!(tid),
          month: Calendar.strftime(last, "%Y-%m"),
          totals: totals,
          at: DateTime.utc_now()
        })
      end

      :ok
    end
  end
end
