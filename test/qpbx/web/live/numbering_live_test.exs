defmodule QPBX.Web.NumberingLiveTest do
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  test "a country fills the number format in; nothing is saved until Save", %{conn: conn} do
    {conn, admin} = signed_in(conn, platform_admin_fixture())
    scope = Core.scope_for(admin)
    {:ok, view, _} = live(conn, ~p"/platform/numbering")

    view
    |> element("#rule_country")
    |> render_change(%{"rule" => %{"country" => "US"}})

    assert has_element?(view, ~s|#rule_country_code[value="1"]|)
    assert has_element?(view, ~s|#rule_international_text[value="011"]|)
    assert Core.number_rule(scope).country_code == "972"

    view |> form("#rule-form", rule: %{ring_tone: "GB"}) |> render_submit()

    assert %{country_code: "1", international_prefixes: ["011"], ring_tone: "GB"} =
             Core.number_rule(scope)
  end

  test "the platform sets a company's country on its page", %{conn: conn} do
    {conn, _} = signed_in(conn, platform_admin_fixture())
    t = tenant_fixture()
    {:ok, view, _} = live(conn, ~p"/platform/tenants/#{t.id}")
    assert has_element?(view, "#tenant-number-format")
    {:ok, view, _} = live(conn, ~p"/platform/tenants/#{t.id}/number-format")
    view |> element("#rule_country") |> render_change(%{"rule" => %{"country" => "GB"}})
    view |> form("#number-format-form") |> render_submit()
    scope = %Core.Scope{kind: :tenant, tenant_id: t.id}
    assert Core.number_rule(scope).country_code == "44"
    view |> element("#reset-format") |> render_click()
    assert Core.number_rule(scope).country_code == "972"
  end

  test "kinds of numbers: added, edited, used by a plan, refused while in use", %{conn: conn} do
    {conn, _} = signed_in(conn, platform_admin_fixture())
    {:ok, view, html} = live(conn, ~p"/platform/numbering")
    assert html =~ "No prefixes yet: every number at home counts as Local"

    view
    |> form("#kind-form", kind: %{name: "Satellite", key: "satellite", position: 5, risky: true})
    |> render_submit()

    assert has_element?(view, "#kind-satellite", "Fraud protection")
    view |> element("#edit-kind-satellite") |> render_click()
    view |> form("#kind-form", kind: %{name: "Satellites"}) |> render_submit()
    assert has_element?(view, "#kind-satellite", "Satellites")
    assert view |> element("#delete-kind-local") |> render_click() =~ "In use"

    {:ok, plan, _} = live(conn, ~p"/platform/plans/new")

    plan
    |> form("#plan-form",
      plan: %{
        name: "Sat",
        allowed_destination_classes: ["satellite"],
        class_minutes: %{"minutes_satellite_per_day" => "7"}
      }
    )
    |> render_submit()

    assert %{
             allowed_destination_classes: ["satellite"],
             class_minutes: %{"minutes_satellite_per_day" => 7}
           } = Enum.find(Core.list_plans(), &(&1.name == "Sat"))
  end

  test "special numbers of another country: saved, replaced, removed", %{conn: conn} do
    {conn, _} = signed_in(conn, platform_admin_fixture())
    {:ok, view, _} = live(conn, ~p"/platform/numbering")

    save = fn cc, text ->
      view
      |> form("#special-form", special: %{country_code: cc, numbers_text: text})
      |> render_submit()
    end

    save.("44", "1XX, 999")
    assert has_element?(view, "#special-44", "1XX, 999")
    save.("44", "1XX")
    refute has_element?(view, "#special-44", "999")
    assert save.("972", "1XX") =~ "is the platform&#39;s own"
    assert has_element?(view, "#special_numbers_text[value='1XX']")
    view |> element("#delete-special-44") |> render_click()
    refute has_element?(view, "#special-44")
  end
end
