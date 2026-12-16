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
end
