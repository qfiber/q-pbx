defmodule QPBX.Reach.Rules do
  @moduledoc """
  The company's calling hours on the clock of the person called (`QPBX.Reach.Settings`). Pure.
  """
  alias QPBX.Core
  alias QPBX.Core.LocalDay

  # As long as a call may wait, and a day for the zones.
  @days_ahead 8

  @doc "The call's own time zone, else the settings', else the company's."
  def zone(call, settings, tenant), do: call.time_zone || settings.time_zone || tenant.timezone

  @doc "`:open` now, or when they open next (nil: not within a week)."
  def hours(settings, holidays, zone, now) do
    if open?(settings, holidays, zone, now),
      do: :open,
      else: {:closed, next_opening(settings, holidays, zone, now)}
  end

  defp open?(settings, holidays, zone, now) do
    rules =
      if settings.rules == [],
        do: [%{days: Enum.to_list(1..7), from: "00:00", to: "00:00"}],
        else: settings.rules

    Core.time_condition_open?(
      %{override: nil, use_holidays: settings.use_holidays, rules: rules},
      holidays,
      now,
      zone
    )
  end

  # They can only open when one of the hours starts, or at midnight (a holiday over).
  defp next_opening(settings, holidays, zone, now) do
    today = now |> DateTime.shift_zone!(zone) |> DateTime.to_date()
    times = ["00:00" | Enum.map(settings.rules, & &1.from)] |> Enum.uniq() |> Enum.sort()

    for(
      day <- 0..@days_ahead,
      time <- times,
      do: LocalDay.at(Date.add(today, day), Time.from_iso8601!(time <> ":00"), zone)
    )
    |> Enum.filter(&(DateTime.after?(&1, now) and open?(settings, holidays, zone, &1)))
    |> Enum.min(DateTime, fn -> nil end)
  end
end
