defmodule QPBX.Core.TimeConditionTest do
  use ExUnit.Case, async: true
  alias QPBX.Core.TimeCondition
  alias QPBX.Core.TimeCondition.Rule

  # Sunday to Thursday 09:00-17:00 (an Israeli week), Friday 09:00-13:00.
  defp tc(opts \\ []) do
    struct(
      TimeCondition,
      Keyword.merge(
        [
          use_holidays: true,
          override: nil,
          rules: [
            %Rule{days: [7, 1, 2, 3, 4], from: "09:00", to: "17:00"},
            %Rule{days: [5], from: "09:00", to: "13:00"}
          ]
        ],
        opts
      )
    )
  end

  defp open?(tc, utc, tz \\ "Asia/Jerusalem", holidays \\ []),
    do: TimeCondition.open?(tc, holidays, DateTime.from_naive!(utc, "Etc/UTC"), tz)

  test "open hours in the tenant's time zone, not UTC" do
    # Sunday 2026-11-29: Jerusalem is UTC+2 in winter. 07:30 UTC is 09:30 there.
    assert open?(tc(), ~N[2026-11-29 07:30:00])
    refute open?(tc(), ~N[2026-11-29 06:30:00])
    # 15:00 UTC is 17:00: closing time is closed.
    refute open?(tc(), ~N[2026-11-29 15:00:00])
    assert open?(tc(), ~N[2026-11-29 14:59:00])
    # The same instant in New York (UTC-5) is 02:30: closed.
    refute open?(tc(), ~N[2026-11-29 07:30:00], "America/New_York")
    # Saturday: no rule.
    refute open?(tc(), ~N[2026-11-28 08:00:00])
    # Friday until 13:00.
    assert open?(tc(), ~N[2026-11-27 10:30:00])
    refute open?(tc(), ~N[2026-11-27 11:30:00])
  end

  test "daylight saving: the local hour is what counts" do
    # Summer (UTC+3): Sunday 2026-07-05, 06:30 UTC is 09:30 local, open; in winter it would be 08:30.
    assert open?(tc(), ~N[2026-07-05 06:30:00])
    refute open?(tc(), ~N[2026-12-06 06:30:00])
    # The day the clocks go back (Sunday 2026-10-25 in Israel): 06:30 UTC is 08:30, closed.
    refute open?(tc(), ~N[2026-10-25 06:30:00])
    assert open?(tc(), ~N[2026-10-25 07:00:00])
  end

  test "a rule past midnight belongs to the day it starts" do
    night = tc(rules: [%Rule{days: [5], from: "22:00", to: "02:00"}])
    # Friday 23:00 local and Saturday 01:30 local are open; Saturday 23:00 is not.
    assert open?(night, ~N[2026-11-27 21:00:00])
    assert open?(night, ~N[2026-11-27 23:30:00])
    refute open?(night, ~N[2026-11-28 21:00:00])
    refute open?(night, ~N[2026-11-27 00:30:00])
  end

  test "holidays close the whole day (local date), unless the condition ignores them" do
    h = [%{starts_on: ~D[2026-11-29], ends_on: ~D[2026-11-30]}]
    refute open?(tc(), ~N[2026-11-29 08:00:00], "Asia/Jerusalem", h)
    refute open?(tc(), ~N[2026-11-30 08:00:00], "Asia/Jerusalem", h)
    assert open?(tc(), ~N[2026-12-01 08:00:00], "Asia/Jerusalem", h)
    assert open?(tc(use_holidays: false), ~N[2026-11-29 08:00:00], "Asia/Jerusalem", h)
    # 22:30 UTC on the 28th is already the 29th in Jerusalem: a holiday there.
    late = tc(rules: [%Rule{days: [7], from: "00:00", to: "23:59"}])
    refute open?(late, ~N[2026-11-28 22:30:00], "Asia/Jerusalem", h)
  end

  test "the override wins over the schedule" do
    refute open?(tc(override: "closed"), ~N[2026-11-29 08:00:00])
    assert open?(tc(override: "open"), ~N[2026-11-28 08:00:00])
  end
end
