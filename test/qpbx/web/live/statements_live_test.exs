defmodule QPBX.Web.StatementsLiveTest do
  @moduledoc "Billing statements: the platform's pages, the reseller's, the CSV and `/v1/billing/statements`."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Billing, Core, Repo}
  alias QPBX.Billing.Day

  @actor {:system, "test"}

  # A direct company and a reseller's, each the whole of April 2026 on a plan of 30 a month.
  setup do
    {:ok, _} = Core.update_platform_settings(%{billing_currency: "EUR"}, @actor)
    plan = plan_fixture(%{name: "Office"})

    {:ok, _} =
      Billing.put_prices(plan, %{monthly: "30", minute_prices: %{"local" => "0.05"}}, @actor)

    {reseller, radmin} = reseller_admin_fixture(%{plan_ids: [plan.id]})
    direct = tenant_fixture(%{name: "=Direct, Ltd", plan_id: plan.id})
    resold = tenant_fixture(%{name: "Resold", plan_id: plan.id})
    {:ok, _} = Billing.put_discount(reseller, "10", @actor)

    for {t, r} <- [{direct, nil}, {resold, reseller}], n <- 0..29 do
      Repo.insert!(%Day{
        tenant_id: t.id,
        tenant_name: t.name,
        reseller_id: r && r.id,
        reseller_name: r && r.name,
        plan_id: plan.id,
        day: Date.add(~D[2026-04-01], n),
        extensions: 0,
        suspended: false,
        seconds: if(n == 0, do: %{"local" => 90}, else: %{})
      })
    end

    %{reseller: reseller, radmin: radmin, direct: direct, resold: resold}
  end

  defp statement(key, id), do: Repo.get_by!(Billing.Statement, [{key, id}])

  test "worked out, read, approved; the reseller's own; the CSV", c do
    platform = signed_in_conn(c.conn, platform_admin_fixture())
    reseller = signed_in_conn(build_conn(), c.radmin)
    csv = ~p"/platform/billing/statements/export?month=2026-04"

    {:ok, view, html} = live(platform, ~p"/platform/billing/statements?month=2026-04")
    assert html =~ "No statements."
    assert view |> element("#draft") |> render_click() =~ "30.10 EUR"

    # Nothing leaves before approval.
    assert platform |> get(csv) |> response(200) |> String.split("\r\n", trim: true) |> length() ==
             1

    {:ok, _, html} = live(reseller, ~p"/reseller/statements")
    assert html =~ "No statements."
    s = statement(:reseller_id, c.reseller.id)

    {:error, {:live_redirect, %{to: "/reseller/statements"}}} =
      live(reseller, ~p"/reseller/statements/#{s.id}")

    {:ok, view, _} = live(platform, ~p"/platform/billing/statements/#{s.id}")
    html = render(view)
    assert html =~ "Plan Office" and html =~ "Resold" and html =~ "0.10 EUR"
    # 30 and 2 minutes at 0.05, 10% off.
    assert html =~ "-3.01 EUR" and html =~ "27.09 EUR"
    assert view |> element("#approve") |> render_click() =~ "Approved, no. "
    refute has_element?(view, "#approve")

    {:ok, _, html} = live(reseller, ~p"/reseller/statements")
    assert html =~ "27.09 EUR"
    {:ok, view, html} = live(reseller, ~p"/reseller/statements/#{s.id}")
    assert html =~ "27.09 EUR" and not has_element?(view, "#approve")

    {:ok, _} = Billing.approve_statement(statement(:tenant_id, c.direct.id), @actor)
    all = platform |> get(csv) |> response(200)
    assert all =~ ~s("'=Direct, Ltd")
    assert all =~ ",discount,,,,,,,,-3.01\r\n"
    refute all =~ "further"

    # A statement's rows add up to its total.
    n = statement(:reseller_id, c.reseller.id).number

    sum =
      for row <- String.split(all, "\r\n"),
          String.starts_with?(row, "#{n},"),
          reduce: Decimal.new(0) do
        sum -> row |> String.split(",") |> List.last() |> Decimal.new() |> Decimal.add(sum)
      end

    assert Decimal.equal?(sum, "27.09")

    own = reseller |> get(~p"/reseller/statements/export") |> response(200)
    assert own =~ "Resold" and not (own =~ "Direct")
  end

  test "an unfinished month is refused; no page or file without the right sign-in", c do
    platform = signed_in_conn(c.conn, platform_admin_fixture())
    month = Date.utc_today() |> Date.to_iso8601() |> String.slice(0, 7)
    {:ok, view, _} = live(platform, ~p"/platform/billing/statements?month=#{month}")
    assert view |> element("#draft") |> render_click() =~ "from the 2nd"

    reseller = signed_in_conn(build_conn(), c.radmin)
    assert reseller |> get(~p"/platform/billing/statements/export") |> redirected_to()
    assert build_conn() |> get(~p"/reseller/statements/export") |> redirected_to()
  end

  test "the API", c do
    api = fn scope ->
      build_conn()
      |> put_req_header(
        "authorization",
        "Bearer " <> api_token_fixture(scope, ["read", "write", "admin"])
      )
      |> put_req_header("content-type", "application/json")
    end

    platform = Core.scope_for(platform_admin_fixture())
    reseller = Core.scope_for(c.radmin)
    draft = "/v1/billing/statements/draft"

    assert api.(platform) |> post(draft, ~s({"month": "2026-04-15"})) |> response(204)
    assert api.(platform) |> post(draft, ~s({})) |> json_response(400)

    assert %{"error" => %{"code" => "month_not_over"}} =
             api.(platform)
             |> post(draft, Jason.encode!(%{month: Date.utc_today()}))
             |> json_response(422)

    list = "/v1/billing/statements?month=2026-04-01"
    assert %{"data" => [_, _]} = api.(platform) |> get(list) |> json_response(200)
    assert api.(platform) |> get("/v1/billing/statements?month=April") |> json_response(400)
    assert %{"data" => []} = api.(reseller) |> get(list) |> json_response(200)

    page = api.(platform) |> get(list <> "&limit=1") |> json_response(200)
    assert %{"data" => [one], "next_cursor" => cursor} = page
    rest = api.(platform) |> get(list <> "&limit=1&cursor=#{cursor}") |> json_response(200)
    assert %{"data" => [two], "next_cursor" => nil} = rest
    assert one["id"] != two["id"]

    id = statement(:reseller_id, c.reseller.id).id
    approve = "/v1/billing/statements/#{id}/approve"
    assert api.(reseller) |> post(approve, "") |> json_response(403)

    assert %{"data" => %{"status" => "approved", "total" => "27.09", "number" => _} = s} =
             api.(platform) |> post(approve, "") |> json_response(200)

    assert %{"error" => %{"code" => "approved"}} =
             api.(platform) |> post(approve, "") |> json_response(422)

    assert [%{"name" => "Resold", "lines" => [%{"kind" => "plan", "amount" => "30.00"} | _]}] =
             s["sections"]

    assert %{"data" => [%{"id" => ^id}]} = api.(reseller) |> get(list) |> json_response(200)
    assert api.(reseller) |> get("/v1/billing/statements/#{id}") |> json_response(200)
    direct = statement(:tenant_id, c.direct.id).id
    assert api.(reseller) |> get("/v1/billing/statements/#{direct}") |> json_response(404)
    tenant = Core.scope_for(user_fixture(c.direct))
    assert api.(tenant) |> get(list) |> json_response(403)
  end
end
