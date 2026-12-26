defmodule QPBX.Core.DateStyleTest do
  @moduledoc "How dates and times are written: the platform's way, a company's own, and no other in pages."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.DateStyle

  @at ~U[2026-12-05 16:19:06Z]

  test "day/month/year and 24 hours until changed; a company's own wins" do
    assert DateStyle.text(@at, nil, :seconds) == "05/12/2026 16:19:06 UTC"
    tenant = tenant_fixture()

    assert DateStyle.text(@at, "Asia/Jerusalem", :datetime, DateStyle.of(tenant)) ==
             "05/12/2026 18:19"

    {:ok, _} = Core.update_platform_settings(%{date_format: "mdy", clock: "12"}, {:system, "t"})
    assert DateStyle.text(@at, "Etc/UTC", :datetime, DateStyle.of(tenant)) == "12/05/2026 4:19 PM"

    {:ok, tenant} = Core.update_tenant(tenant, %{date_format: "ymd", clock: "24"}, {:system, "t"})
    style = DateStyle.of(tenant.id)
    assert DateStyle.text(@at, "Etc/UTC", :datetime, style) == "2026-12-05 16:19"
    assert DateStyle.text(~D[2026-12-05], nil, :date, style) == "2026-12-05"

    assert {:error, cs} = Core.update_platform_settings(%{date_format: "x"}, {:system, "t"})
    assert errors_on(cs)[:date_format]
  end

  test "no page or email writes a date its own way" do
    # Programs read the first two: an exported trace, a month as a key.
    allowed = ~w(telephony/traces.ex telephony/usage_alerts.ex core/date_style.ex)

    own =
      for f <- Path.wildcard("lib/qpbx/**/*.ex"),
          not String.ends_with?(f, allowed),
          File.read!(f) =~ ~r/strftime|>\{\w+\.(\w+_at|until)( \|\| "—")?\}/,
          do: f

    assert own == []
  end
end
