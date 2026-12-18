# Created here so the table outlives individual test processes.
QPBX.FakeHelper.reset()
ExUnit.start()

# The tests' platform is in Israel (its numbers are in them); a new server has no country.
unless QPBX.Core.Numbering.platform_rule().country_code do
  {:ok, _} =
    QPBX.Core.put_number_rule(
      %QPBX.Core.Scope{kind: :platform},
      QPBX.Core.number_format_of("IL"),
      {:system, "test"}
    )
end

# The welcome steps finished once here, not by every platform admin fixture: each would update
# the one platform settings row and hold its lock for its whole test, and parallel tests queued
# on it until one timed out.
if is_nil(QPBX.Core.platform_settings().welcome_finished_at),
  do: {:ok, _} = QPBX.Core.finish_welcome({:system, "test"})

Ecto.Adapters.SQL.Sandbox.mode(QPBX.Repo, :manual)
