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

Ecto.Adapters.SQL.Sandbox.mode(QPBX.Repo, :manual)
