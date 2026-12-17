defmodule QPBX.Web.UITest do
  use QPBX.DataCase, async: true
  import QPBX.Web.UI, only: [local_time: 2, local_time: 3, duration: 1]

  test "local_time: the zone's time, UTC said when the zone is unknown, nothing for no time" do
    at = ~U[2026-12-03 10:05:09Z]
    assert local_time(at, "Asia/Jerusalem") == "03/12/2026 12:05"
    assert local_time(at, nil, :clock_seconds) == "10:05:09 UTC"
    assert local_time(at, "Nowhere/Here", :clock) == "10:05 UTC"
    assert local_time(nil, "Asia/Jerusalem") == ""
  end

  test "duration in minutes and seconds" do
    assert duration(75) == "1:15"
    assert duration(9) == "0:09"
  end
end
