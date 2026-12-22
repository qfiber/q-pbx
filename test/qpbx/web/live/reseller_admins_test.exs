defmodule QPBX.Web.ResellerAdminsTest do
  @moduledoc "Reseller admins (R-2): invited by the platform, signing in at /reseller with two-factor, kept out of platform and company pages, out while their reseller is suspended."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  test "the platform invites one; removed, it is gone", %{conn: conn} do
    {:ok, r} = Core.create_reseller(%{name: "Acme Telecom", slug: "acme-tel"}, {:system, "t"})
    {conn, admin} = signed_in(conn, platform_admin_fixture())
    {:ok, view, _} = live(conn, ~p"/platform/resellers/#{r.id}")

    view
    |> form("#admin-form", admin: %{name: "Dana", email: "dana@acme.example"})
    |> render_submit()

    assert [%{email: "dana@acme.example"} = a] = Core.list_reseller_admins(r)
    assert render(view) =~ "dana@acme.example"
    view |> element("#remove-admin-#{a.id}") |> render_click()
    assert Core.list_reseller_admins(r) == []

    token = api_token_fixture(Core.scope_for(admin), ~w(read write))
    api = fn -> build_conn() |> put_req_header("authorization", "Bearer " <> token) end

    assert %{"data" => %{"id" => id, "email" => "lee@acme.example"} = body} =
             api.()
             |> post(~p"/v1/resellers/#{r.id}/admins", %{name: "Lee", email: "lee@acme.example"})
             |> json_response(201)

    refute Map.has_key?(body, "hashed_password")

    assert %{"data" => [_]} =
             api.() |> get(~p"/v1/resellers/#{r.id}/admins") |> json_response(200)

    assert api.() |> delete(~p"/v1/resellers/#{r.id}/admins/#{id}") |> response(204)
  end

  test "signs in at /reseller, sees its home, not the platform's or a company's", %{conn: conn} do
    {reseller, admin} = reseller_admin_fixture(%{max_tenants: 4})
    {:ok, _} = Core.finish_reseller_onboarding(reseller, admin)
    {conn, _} = signed_in(conn, admin)

    {:ok, _view, html} = live(conn, ~p"/reseller")
    assert html =~ reseller.name
    assert html =~ "0 of 4"
    assert {:ok, _, _} = live(conn, ~p"/reseller/account")

    assert {:error, {:redirect, _}} = live(conn, ~p"/platform")
    assert redirected_to(get(conn, ~p"/platform/tenants")) == ~p"/platform/login"
    assert redirected_to(get(conn, ~p"/app")) == ~p"/reseller"

    # The other login pages do not take its password.
    conn2 =
      post(build_conn(), ~p"/platform/login", login: %{email: admin.email, password: password()})

    assert html_response(conn2, 200) =~ "Wrong email or password"
  end

  test "a suspended reseller's admins are signed out and cannot sign in", %{conn: conn} do
    {reseller, admin} = reseller_admin_fixture()
    {conn, _} = signed_in(conn, admin)
    {:ok, _} = Core.suspend(reseller, {:system, "t"})

    assert redirected_to(get(conn, ~p"/reseller")) == ~p"/reseller/login"

    conn2 =
      post(build_conn(), ~p"/reseller/login", login: %{email: admin.email, password: password()})

    assert html_response(conn2, 200) =~ "This reseller is suspended"
  end
end
