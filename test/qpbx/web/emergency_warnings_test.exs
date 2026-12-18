defmodule QPBX.Web.EmergencyWarningsTest do
  @moduledoc "What could stop emergency calls (#60): the list, the health check, the platform pages."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Web.EmergencyWarnings
  alias QPBX.Web.Health.Checks

  @actor {:system, "test"}

  setup do
    p = Core.scope_for(platform_admin_fixture())

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "Carrier", auth_mode: "ip", addresses: [%{host: "192.0.2.70"}]},
        @actor
      )

    %{p: p, trunk: trunk}
  end

  test "a country with companies and no route; a route's trunk switched off or down", %{
    p: p,
    trunk: trunk
  } do
    assert Core.emergency_coverage() == %{
             uncovered: [],
             routes: [],
             located: [],
             unaddressed: %{},
             clashes: []
           }

    assert {:not_configured, _} = Checks.emergency(trunks: %{})

    # A company in Israel (the platform's country), no route for it.
    tenant_fixture()
    assert [{:no_routes, "972"}] = EmergencyWarnings.list(Core.emergency_coverage(), %{})
    assert {:error, detail} = Checks.emergency(trunks: %{})
    assert detail =~ "country +972 have no emergency route"

    {:ok, _} = Core.create_emergency_route(p, %{number: "100", trunk_id: trunk.id}, @actor)
    assert EmergencyWarnings.list(Core.emergency_coverage(), %{}) == []
    assert {:ok, "1 routes ready"} = Checks.emergency(trunks: %{})

    # The trunk monitor sees it down.
    down = %{trunk.id => %{name: "Carrier", up: false, reason: "no answer"}}

    assert [{:trunk_down, %{number: "100"}, "no answer"} = w] =
             EmergencyWarnings.list(Core.emergency_coverage(), down)

    assert EmergencyWarnings.text(w) =~ "trunk Carrier, which is down (no answer)"

    # Switched off: whatever the monitor last said.
    {:ok, _} = Core.update_trunk(p, trunk, %{enabled: false}, @actor)
    assert [{:trunk_off, _} = w] = EmergencyWarnings.list(Core.emergency_coverage(), down)
    assert EmergencyWarnings.text(w) =~ "switched off or deleted"
  end

  test "a company number made before the emergency route is named", %{p: p, trunk: trunk} do
    t = tenant_fixture(name: "Dental")
    scope = Core.scope_for(user_fixture(t))
    {:ok, _} = Core.create_extension(scope, %{number: "101", name: "Reception"}, @actor)
    {:ok, _} = Core.create_emergency_route(p, %{number: "101", trunk_id: trunk.id}, @actor)

    assert [{:inside_number, "Dental", ["101"]} = w] =
             EmergencyWarnings.list(Core.emergency_coverage(), %{})

    assert EmergencyWarnings.text(w) =~ "Company Dental has 101 inside"
    assert {:error, detail} = Checks.emergency(trunks: %{})
    assert detail =~ "Dental"
  end

  test "the dashboard and the numbering page show the warnings; the numbering page the carrier note",
       %{conn: conn, trunk: trunk, p: p} do
    tenant_fixture()
    conn = signed_in_conn(conn, platform_admin_fixture())

    {:ok, view, _} = live(conn, ~p"/platform")
    assert view |> element("#emergency-warnings") |> render() =~ "+972 have no emergency route"

    {:ok, view, _} = live(conn, ~p"/platform/numbering")
    assert has_element?(view, "#emergency-warnings")
    assert view |> element("#emergency-carrier-note") |> render() =~ "exactly as dialled"

    {:ok, _} = Core.create_emergency_route(p, %{number: "100", trunk_id: trunk.id}, @actor)
    {:ok, view, _} = live(conn, ~p"/platform")
    refute has_element?(view, "#emergency-warnings")
  end

  test "the caller's location: a trunk sending none while companies have locations; numbers its carrier keeps no address for",
       %{p: p, trunk: trunk} do
    t = tenant_fixture()
    s = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, _} = Core.create_emergency_route(p, %{number: "100", trunk_id: trunk.id}, @actor)

    {:ok, _} =
      Core.create_did(p, %{number: "+97248000005", trunk_id: trunk.id, tenant_id: t.id}, @actor)

    assert EmergencyWarnings.list(Core.emergency_coverage(), %{}) == []

    # A location the trunk (set to send none) never sends.
    {:ok, hq} = Core.create_location(s, %{name: "HQ", country: "IL"}, @actor)
    assert [{:no_location_sent, _} = w] = EmergencyWarnings.list(Core.emergency_coverage(), %{})
    assert EmergencyWarnings.text(w) =~ "trunk Carrier, which sends no location"

    # Sent with the call: fine.
    {:ok, trunk} = Core.update_trunk(p, trunk, %{emergency_location: "with_call"}, @actor)
    assert EmergencyWarnings.list(Core.emergency_coverage(), %{}) == []

    # Kept by number: the number has no address (no default, no location calls back from it).
    {:ok, _} = Core.update_trunk(p, trunk, %{emergency_location: "by_number"}, @actor)

    assert [{:numbers_unaddressed, _, 1} = w] =
             EmergencyWarnings.list(Core.emergency_coverage(), %{})

    assert EmergencyWarnings.text(w) =~ "but 1 company number has none"

    {:ok, _} = Core.update_location(s, hq, %{is_default: true}, @actor)
    assert EmergencyWarnings.list(Core.emergency_coverage(), %{}) == []
  end
end
