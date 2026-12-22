defmodule QPBX.Web.ResellerWelcomeTest do
  @moduledoc "The reseller onboarding wizard: name, logos, address and email, each with the platform's instead; the home opening it until finished; the logo served; the API."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  import Swoosh.TestAssertions
  alias QPBX.Core

  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, "rest">>

  test "a new reseller admin goes through the wizard", %{conn: conn} do
    {reseller, admin} = reseller_admin_fixture(%{slug: "acme-tel"})
    {conn, _} = signed_in(conn, admin)

    assert {:error, {:live_redirect, %{to: "/reseller/welcome"}}} = live(conn, ~p"/reseller")
    {:ok, view, _} = live(conn, ~p"/reseller/welcome")

    view
    |> form("#brand-form",
      brand: %{product_name: "Acme Voice", support_email: "help@acme.example"}
    )
    |> render_submit()

    assert Core.get_reseller!(reseller.id).product_name == "Acme Voice"

    {:ok, view, _} = live(conn, ~p"/reseller/welcome?step=logo")

    view
    |> file_input("#logo-light-form", :logo_light, [
      %{name: "logo.png", content: @png, type: "image/png"}
    ])
    |> render_upload("logo.png")

    view |> form("#logo-light-form") |> render_submit()
    r = Core.get_reseller!(reseller.id)
    assert r.logo_light
    assert response(get(build_conn(), "/brand/#{r.id}/light"), 200) == @png
    assert response(get(build_conn(), "/brand/#{r.id}/dark"), 404)

    view |> element("#use-platform") |> render_click()
    refute Core.get_reseller!(reseller.id).logo_light

    {:ok, view, html} = live(conn, ~p"/reseller/welcome?step=address")
    assert html =~ "acme-tel.#{Core.sip_base_domain()}"

    assert view
           |> form("#brand-form", brand: %{portal_domain: "x.#{Core.sip_base_domain()}"})
           |> render_submit() =~
             "already your default address"

    view |> form("#brand-form", brand: %{portal_domain: "portal.acme.example"}) |> render_submit()
    assert render(view) =~ "CNAME"

    {:ok, view, _} = live(conn, ~p"/reseller/welcome?step=email")

    view
    |> form("#brand-form",
      brand: %{smtp_host: "mail.acme.example", mail_from: "noreply@acme.example"}
    )
    |> render_submit()

    assert Core.get_reseller!(reseller.id).smtp_host == "mail.acme.example"
    view |> form("#brand-form", brand: %{smtp_host: "8.8.8.8"}) |> render_submit()
    view |> element("#test-mail") |> render_click()
    assert has_element?(view, "#test-ok")
    assert_email_sent(from: {"Acme Voice", "noreply@acme.example"}, to: [admin.email])

    view |> element("#use-platform") |> render_click()
    assert Core.get_reseller!(reseller.id).smtp_host == nil

    view |> element("#welcome-finish") |> render_click()
    assert {:ok, _, html} = live(conn, ~p"/reseller")
    assert html =~ reseller.name
  end

  test "the platform sets a reseller's brand through the API", %{conn: conn} do
    {r, _} = reseller_admin_fixture()
    {_conn, admin} = signed_in(conn, platform_admin_fixture())
    token = api_token_fixture(Core.scope_for(admin), ~w(read write))
    api = fn -> build_conn() |> put_req_header("authorization", "Bearer " <> token) end

    assert %{"data" => %{"product_name" => "Acme Voice"} = body} =
             api.()
             |> patch(~p"/v1/resellers/#{r.id}/brand", %{product_name: "Acme Voice"})
             |> json_response(200)

    refute Map.has_key?(body, "smtp_password")

    assert %{"data" => %{"logo_dark" => key}} =
             api.()
             |> put_req_header("content-type", "image/png")
             |> put(~p"/v1/resellers/#{r.id}/logos/dark", @png)
             |> json_response(200)

    assert key

    assert %{"error" => %{"code" => "not_an_image"}} =
             api.()
             |> put_req_header("content-type", "image/png")
             |> put(~p"/v1/resellers/#{r.id}/logos/dark", "<svg/>")
             |> json_response(422)

    assert %{"data" => %{"logo_dark" => nil}} =
             api.() |> delete(~p"/v1/resellers/#{r.id}/logos/dark") |> json_response(200)
  end
end
