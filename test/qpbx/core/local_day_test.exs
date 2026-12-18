defmodule QPBX.Core.LocalDayTest do
  use ExUnit.Case, async: true
  alias QPBX.Core.LocalDay

  test "a moment in a zone's local time; an unknown zone or none leaves it as it is" do
    at = ~U[2026-12-31 22:30:00Z]
    assert LocalDay.local(at, "Asia/Jerusalem") |> DateTime.to_date() == ~D[2027-01-01]
    assert LocalDay.local(at, "Nowhere/Else") == at
    assert LocalDay.local(at, nil) == at
  end

  test "a local time in UTC; in a clock change's gap, the first moment after it" do
    assert LocalDay.at(~D[2026-07-01], ~T[09:00:00], "Asia/Jerusalem") == ~U[2026-07-01 06:00:00Z]

    assert LocalDay.at(~D[2026-03-08], ~T[02:30:00], "America/New_York") ==
             ~U[2026-03-08 07:00:00Z]
  end
end
