defmodule QPBX.Web.BrandLiveTest do
  @moduledoc "The brand on the sign-in page by address and in the portal; a company's brand page and its API."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}
  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, "rest">>

  setup :sign_in_tenant_admin

  test "the sign-in page has the brand of its address" do
    {r, _} = reseller_admin_fixture()

    {:ok, r} =
      Core.update_reseller_brand(
        r,
        %{product_name: "Acme Voice", support_url: "https://help.acme.example"},
        @actor
      )

    {:ok, r} = QPBX.Notify.put_brand_logo(r, "light", @png, @actor)
    page = fn host -> %{build_conn() | host: host} |> get(~p"/login") |> html_response(200) end

    html = page.(Core.reseller_default_address(r))
    assert html =~ "Acme Voice" and html =~ "/brand/#{r.id}/light" and html =~ "help.acme.example"
    assert html =~ ~s(id="credit-source")
    refute html =~ "Q-PBX"
    assert page.("www.example.com") =~ "Q-PBX"
  end

  test "a company's brand page and API", %{conn: conn, tenant: t, scope: s} do
    {:ok, _, html} = live(conn, ~p"/app/brand")
    assert html =~ "Your plan does not include"

    {:ok, _} =
      Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{"branding" => true}}, @actor)

    {:ok, view, _} = live(conn, ~p"/app/brand")

    assert view |> form("#brand-form", brand: %{support_url: "http://x"}) |> render_submit() =~
             "must start with https://"

    view
    |> form("#brand-form", brand: %{product_name: "Dental", support_url: ""})
    |> render_submit()

    view
    |> file_input("#logo-dark-form", :logo_dark, [
      %{name: "l.png", content: @png, type: "image/png"}
    ])
    |> render_upload("l.png")

    view |> form("#logo-dark-form") |> render_submit()
    assert response(get(build_conn(), "/brand/#{t.id}/dark"), 200) == @png

    html = conn |> get(~p"/app") |> html_response(200)
    assert html =~ "· Dental" and html =~ "/brand/#{t.id}/dark"
    refute html =~ "credit-qfiber"

    view |> element("#remove-logos") |> render_click()
    assert response(get(build_conn(), "/brand/#{t.id}/dark"), 404)

    {:ok, _, token} = Core.create_api_key(s, %{name: "k", scopes: ~w(read write)}, @actor)
    api = fn -> build_conn() |> put_req_header("authorization", "Bearer " <> token) end

    assert %{"data" => %{"product_name" => "Dental", "logo_dark" => false}} =
             api.() |> get("/v1/brand") |> json_response(200)

    assert %{"data" => %{"product_name" => nil}} =
             api.() |> patch("/v1/brand", %{product_name: nil}) |> json_response(200)

    put_logo = fn body ->
      api.() |> put_req_header("content-type", "image/png") |> put("/v1/brand/logos/light", body)
    end

    assert %{"data" => %{"logo_light" => true}} = @png |> put_logo.() |> json_response(200)
    assert %{"error" => %{"code" => "not_an_image"}} = "x" |> put_logo.() |> json_response(422)

    assert %{"data" => %{"logo_light" => false}} =
             api.() |> delete("/v1/brand/logos/light") |> json_response(200)

    {:ok, _} = Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{}}, @actor)

    assert %{"error" => %{"code" => "not_in_plan"}} =
             api.() |> patch("/v1/brand", %{product_name: "D"}) |> json_response(422)
  end
end
