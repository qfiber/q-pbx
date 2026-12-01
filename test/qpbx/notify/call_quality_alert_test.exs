defmodule QPBX.Notify.CallQualityAlertTest do
  @moduledoc "Poor call audio: an alert for the tenant's admins at the third poor leg within 15 minutes."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Events, Notify}
  alias QPBX.Events.CallQuality

  test "two poor legs say nothing; the third raises one alert, later ones are its repeats" do
    t = tenant_fixture()
    admin = user_fixture(t, "tenant_admin")
    start_supervised!(QPBX.Notify.Sources)
    scope = Core.scope_for(admin)

    poor = fn n ->
      Events.publish(%CallQuality{
        tenant_id: t.id,
        call_id: "c#{n}",
        leg: "a",
        mos: 3.1,
        loss_pct: 4.0,
        at: DateTime.utc_now()
      })

      # Sources handles events in order; a call to it waits for the ones before.
      :sys.get_state(QPBX.Notify.Sources)
    end

    poor.(1)
    poor.(2)
    assert Notify.list_alerts(scope, %{}) == []
    poor.(3)

    assert [%{kind: "poor_call_quality", title: "Poor call audio", severity: "warning"} = a] =
             Notify.list_alerts(scope, %{})

    assert a.message =~ "3 call legs had poor audio"
    poor.(4)
    assert [%{count: count}] = Notify.list_alerts(scope, %{})
    assert count >= 2
  end
end
