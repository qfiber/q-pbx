defmodule QPBX.Web.DomainLiveTest do
  @moduledoc "A company's domain page and API; which pages open on whose address; passkeys away from the base domain."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  setup :sign_in_tenant_admin

  defp at(host), do: %{build_conn() | host: host}

  test "the page and the API", %{conn: conn, tenant: t, scope: s} do
    {:ok, view, html} = live(conn, ~p"/app/domain")
    assert html =~ "https://" <> t.sip_domain
    refute html =~ "CNAME"

    save = fn d ->
      view |> form("#domain-form", domain: %{custom_domain: d}) |> render_submit()
    end

    assert save.("nope") =~ "is not a domain name"
    assert save.("pbx.d.example") =~ "CNAME"

    {:ok, _, token} = Core.create_api_key(s, %{name: "k", scopes: ~w(read write)}, @actor)
    api = fn -> build_conn() |> put_req_header("authorization", "Bearer " <> token) end

    assert %{"data" => %{"custom_domain" => "pbx.d.example", "state" => _}} =
             api.() |> get("/v1/domain") |> json_response(200)

    assert %{"data" => %{"custom_domain" => nil, "state" => nil, "default_address" => default}} =
             api.() |> put("/v1/domain", %{custom_domain: nil}) |> json_response(200)

    assert default == t.sip_domain
  end

  test "platform and reseller pages open on the platform's and that reseller's addresses only", %{
    tenant: t
  } do
    {r, _} = reseller_admin_fixture()
    {:ok, r} = Core.update_reseller_brand(r, %{portal_domain: "portal.acme.example"}, @actor)
    {_, other} = reseller_admin_fixture()

    for host <- ["www.example.com", "portal.acme.example", Core.reseller_default_address(r)],
        do: assert(host |> at() |> get(~p"/reseller/login") |> html_response(200))

    assert t.sip_domain |> at() |> get(~p"/reseller/login") |> response(404)
    assert "portal.acme.example" |> at() |> get(~p"/platform/login") |> response(404)
    assert t.sip_domain |> at() |> get(~p"/platform/login") |> response(404)
    assert t.sip_domain |> at() |> get(~p"/login") |> html_response(200)

    {conn, _} = signed_in(build_conn(), other)
    assert %{conn | host: "portal.acme.example"} |> get(~p"/reseller/account") |> response(404)
    assert conn |> get(~p"/reseller/account") |> html_response(200)
  end

  test "on an own domain no passkey is offered", %{tenant: t} do
    {:ok, _} = Core.update_tenant_domain(t, %{custom_domain: "pbx.d.example"}, @actor)
    user = user_fixture(t)

    setup_page = fn host ->
      host
      |> at()
      |> Plug.Test.init_test_session(pending: {"user", user.id, System.os_time(:second)})
      |> get(~p"/2fa/setup")
      |> html_response(200)
    end

    assert setup_page.("www.example.com") =~ "passkey-create"
    refute setup_page.("pbx.d.example") =~ "passkey-create"
  end
end
