defmodule QPBX.Web.LogoTest do
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest, only: [render_component: 2]
  alias QPBX.Web.Logo

  test "the login page shows the logo, and every page links the favicons", %{conn: conn} do
    html = conn |> get(~p"/login") |> html_response(200)
    assert html =~ ~s(class="qpbx-logo h-9 sm:h-10 w-auto")
    assert html =~ ~s(id="home-logo")
    assert html =~ ~s(href="/images/logo-mark.svg")
    assert html =~ ~s(href="/favicon.ico")
  end

  test "the logo component draws the three hexagons and the name from the SVG file" do
    html = render_component(&Logo.logo/1, [])
    assert length(Regex.scan(~r/<path /, html)) == 4
    mark = render_component(&Logo.logo/1, mark_only: true)
    assert length(Regex.scan(~r/<path /, mark)) == 3
    assert mark =~ ~s(viewBox="0 0 231 268")
  end

  test "a brand with a name and no logo shows its name, not our logo or icon", %{conn: conn} do
    {r, _} = QPBX.Fixtures.reseller_admin_fixture()
    {:ok, r} = QPBX.Core.update_reseller_brand(r, %{product_name: "Acme Voice"}, {:system, "t"})
    brand = QPBX.Core.brand(r)

    for opts <- [[brand: brand], [brand: brand, mark_only: true]] do
      html = render_component(&Logo.logo/1, opts)
      assert html =~ "Acme Voice"
      refute html =~ "<svg"
    end

    conn = %{conn | host: QPBX.Core.reseller_default_address(r)}
    html = conn |> get("/reseller/login") |> html_response(200)
    assert html =~ ~s(rel="icon" href="data:,")
    refute html =~ "logo-mark.svg" or html =~ ~s(aria-label="Q-PBX")
  end
end
