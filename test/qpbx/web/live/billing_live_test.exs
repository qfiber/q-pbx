defmodule QPBX.Web.BillingLiveTest do
  @moduledoc "The platform's Billing pages and `/v1/billing`."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Billing, Core}

  test "the currency, a plan's prices and a discount", %{conn: conn} do
    t = tenant_fixture(%{name: "Dental"})
    {conn, _} = signed_in(conn, platform_admin_fixture())
    {:ok, view, html} = live(conn, ~p"/platform/billing")
    assert html =~ "Not billed"

    assert view |> form("#currency-form", currency: %{billing_currency: "??"}) |> render_submit() =~
             "three-letter currency code"

    view |> form("#currency-form", currency: %{billing_currency: "ils"}) |> render_submit()

    view |> element("#edit-price-#{t.plan_id}") |> render_click()
    assert_patch(view, ~p"/platform/billing/plans/#{t.plan_id}")
    form = &form(view, "#price-form", price: &1)

    assert form.(%{monthly: "-3"}) |> render_change() =~ "is not a price"

    form.(%{
      monthly: "99.9",
      included_minutes: "300",
      included_classes: ["local"],
      minute_prices: %{"local" => "0.05"}
    })
    |> render_submit()

    assert_patch(view, ~p"/platform/billing")
    assert view |> element("#price-#{t.plan_id}") |> render() =~ "99.9"

    assert [%{included_classes: ["local"], minute_prices: %{"local" => "0.05"}}] =
             Billing.list_prices()

    discount = &form(view, "#discount-form", discount: %{owner: "tenant:#{t.id}", percent: &1})
    assert discount.("120") |> render_submit() =~ "must be less than or equal to 100"
    discount.("15") |> render_submit()
    assert view |> element("#discount-tenant-#{t.id}") |> render() =~ "15%"

    {:ok, view, _} = live(conn, ~p"/platform/billing/plans/#{t.plan_id}")
    view |> element("#remove-prices") |> render_click()
    assert Billing.list_prices() == []
  end

  test "the API: platform keys only", %{conn: _} do
    t = tenant_fixture()

    key = fn scope ->
      put_req_header(
        build_conn(),
        "authorization",
        "Bearer " <> api_token_fixture(scope, ["read", "write", "admin"])
      )
      |> put_req_header("content-type", "application/json")
    end

    platform = Core.scope_for(platform_admin_fixture())
    api = fn -> key.(platform) end
    path = "/v1/billing/prices/#{t.plan_id}"

    assert %{"data" => %{"billing_currency" => "USD"}} =
             api.()
             |> patch("/v1/platform-settings", ~s({"billing_currency": "USD"}))
             |> json_response(200)

    assert %{"data" => %{"monthly" => "20", "minute_prices" => %{"local" => "0.02"}}} =
             api.()
             |> put(path, ~s({"monthly": "20", "minute_prices": {"local": 0.02}}))
             |> json_response(200)

    assert %{"data" => [%{"plan_id" => id}]} =
             api.() |> get("/v1/billing/prices") |> json_response(200)

    assert id == t.plan_id

    discount = "/v1/billing/discounts/tenants/#{t.id}"
    assert api.() |> put(discount, ~s({"percent": 10})) |> response(204)
    assert api.() |> put(discount, ~s({})) |> json_response(400)

    assert %{"data" => [%{"percent" => "10"}]} =
             api.() |> get("/v1/billing/discounts") |> json_response(200)

    assert api.() |> put(discount, ~s({"percent": null})) |> response(204)
    assert api.() |> delete(path) |> response(204)
    assert api.() |> delete(path) |> json_response(404)

    tenant = Core.scope_for(user_fixture(t))
    assert key.(tenant) |> get("/v1/billing/prices") |> json_response(403)
    assert key.(tenant) |> put(discount, ~s({"percent": 100})) |> json_response(403)
  end
end
