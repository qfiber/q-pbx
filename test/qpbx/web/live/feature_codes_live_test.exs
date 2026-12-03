defmodule QPBX.Web.FeatureCodesLiveTest do
  @moduledoc "The feature codes page and API."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  test "change a code, see a clash refused, back to the default", %{conn: conn} do
    {conn, admin} = signed_in(conn, user_fixture(tenant_fixture(), "tenant_admin"))
    s = Core.scope_for(admin)
    {:ok, view, html} = live(conn, ~p"/app/feature-codes")
    assert html =~ ~s(value="*78")

    html = view |> form("#feature-codes-form", codes: %{dnd_on: "*21"}) |> render_submit()
    assert html =~ "Feature codes saved." and html =~ "default *78"
    assert %{"dnd_on" => "*21"} = Core.feature_codes(s)

    html = view |> form("#feature-codes-form", codes: %{dnd_off: "*2"}) |> render_submit()
    assert html =~ "clashes with"
    assert %{"dnd_off" => "*79"} = Core.feature_codes(s)

    view |> form("#feature-codes-form", codes: %{dnd_on: "", dnd_off: "*79"}) |> render_submit()
    assert %{"dnd_on" => "*78"} = Core.feature_codes(s)
  end
end
