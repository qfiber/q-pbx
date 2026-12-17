defmodule QPBX.Core.PlatformLimitsTest do
  @moduledoc "The platform's limits: today's values until changed, ranges, and each used where it counts."
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.{ApiKey, LoginGuard, Sessions}
  alias QPBX.Integrations

  @actor {:system, "test"}

  defp set(attrs), do: {:ok, _} = Core.update_platform_limits(attrs, @actor)

  test "what they were until changed; refused past the range; audited" do
    assert %{login_failures: 5, session_hours: 12, api_requests_per_minute: 600} =
             Core.platform_limits()

    for {field, v} <- [session_hours: 13, session_idle_minutes: 16, login_failures: 0] do
      assert {:error, cs} = Core.update_platform_limits(%{field => v}, @actor)
      assert errors_on(cs)[field]
    end

    set(%{poor_calls: 4})
    assert Enum.any?(Core.list_audit_logs(), &(&1.action == "platform_limits.update"))
  end

  test "sign-in: the failures before a block and its length" do
    set(%{login_failures: 3, login_block_hours: 2})
    ip = {198, 51, 100, 9}
    assert :ok = LoginGuard.failure(ip)
    assert :ok = LoginGuard.failure(ip)
    assert {:blocked, until} = LoginGuard.failure(ip)
    assert_in_delta DateTime.diff(until, DateTime.utc_now()), 7200, 5
  end

  test "sessions: their length, and the time without activity" do
    set(%{session_hours: 2, session_idle_minutes: 5})
    {_, session} = Sessions.create(user_fixture())
    assert_in_delta DateTime.diff(session.expires_at, DateTime.utc_now()), 7200, 5
    assert Sessions.idle_timeout() == 300
  end

  test "the platform keys' requests, webhook tries, upload sizes" do
    set(%{api_requests_per_minute: 50, webhook_retry_hours: 1, fax_upload_mb: 2})
    assert QPBX.Core.ApiKeys.rate_limit(%ApiKey{tenant: nil}) == 50
    now = DateTime.utc_now()
    refute Integrations.webhook_give_up?(now, 1)
    assert Integrations.webhook_give_up?(DateTime.add(now, -3600), 1)
    assert Core.max_upload(:fax) == 2_000_000
    assert Core.max_upload(:audio) == 5_000_000
  end

  test "a CSV file's rows and size, as set" do
    scope = Core.scope_for(user_fixture())
    rows = "number\n" <> Enum.map_join(101..104, "\n", &to_string/1)
    assert {:ok, _} = QPBX.Migration.csv_dry_run(:extensions, scope, rows)
    set(%{csv_rows: 3})
    assert {:error, :too_many_rows} = QPBX.Migration.csv_dry_run(:extensions, scope, rows)
    assert Core.max_upload(:csv) == 2_000_000 and Core.max_upload(:backup) == 200_000_000
  end
end
