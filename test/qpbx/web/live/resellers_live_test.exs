defmodule QPBX.Web.ResellersLiveTest do
  @moduledoc "The platform's Resellers pages and `/v1/resellers`: create, change, a company put under one, refused deletion, delete."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  test "made, changed, given a company and deleted; the API", %{conn: conn} do
    plan = plan_fixture()
    t = tenant_fixture(%{plan_id: plan.id})
    {conn, admin} = signed_in(conn, platform_admin_fixture())

    {:ok, view, _} = live(conn, ~p"/platform/resellers/new")

    view
    |> form("#reseller-form",
      reseller: %{
        name: "Acme Telecom",
        slug: "acme-telecom",
        max_tenants: "3",
        plan_ids: [plan.id]
      }
    )
    |> render_submit()

    [{r, 0}] = Core.list_resellers()
    assert r.plan_ids == [plan.id] and r.max_tenants == 3
    assert_patch(view, ~p"/platform/resellers/#{r.id}")

    view |> form("#reseller-form", reseller: %{max_tenants: ""}) |> render_submit()
    assert Core.get_reseller!(r.id).max_tenants == nil

    {:ok, tv, _} = live(conn, ~p"/platform/tenants/#{t.id}")
    tv |> form("#tenant-form", tenant: %{reseller_id: r.id}) |> render_submit()
    assert Core.get_tenant!(t.id).reseller_id == r.id

    {:ok, view, html} = live(conn, ~p"/platform/resellers/#{r.id}")
    assert html =~ t.name
    view |> element("#delete-reseller") |> render_click()
    assert render(view) =~ "Move its organizations"

    {:ok, _, html} = live(conn, ~p"/platform/tenants")
    assert html =~ "Acme Telecom"

    token = api_token_fixture(Core.scope_for(admin), ~w(read write))
    api = fn -> build_conn() |> put_req_header("authorization", "Bearer " <> token) end

    assert %{"data" => [%{"slug" => "acme-telecom", "plan_ids" => [_]}]} =
             api.() |> get("/v1/resellers") |> json_response(200)

    assert %{"error" => %{"code" => "has_tenants"}} =
             api.() |> delete("/v1/resellers/#{r.id}") |> json_response(422)

    assert %{"data" => %{"reseller_id" => nil}} =
             api.() |> patch("/v1/tenants/#{t.id}", %{reseller_id: nil}) |> json_response(200)

    assert %{"data" => %{"id" => id2}} =
             api.() |> post("/v1/resellers", %{name: "Two", slug: "two"}) |> json_response(201)

    assert %{"data" => %{"max_numbers" => 50}} =
             api.() |> patch("/v1/resellers/#{id2}", %{max_numbers: 50}) |> json_response(200)

    assert api.() |> delete("/v1/resellers/#{r.id}") |> response(204)
    assert [{%{name: "Two"}, 0}] = Core.list_resellers()
  end
end
