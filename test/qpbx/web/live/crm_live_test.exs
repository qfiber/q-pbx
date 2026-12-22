defmodule QPBX.Web.CrmLiveTest do
  @moduledoc "The company's HubSpot page and `/v1/crm/hubspot`: the plan's switch, the key checked and saved, the test, removing it."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  setup do
    {:ok, status} = Agent.start_link(fn -> 200 end)

    base =
      QPBX.HttpsReceiver.start(fn _conn, _body ->
        {Agent.get(status, & &1), ~s({"results": [], "message": "no"})}
      end)

    old = Application.get_env(:qpbx, QPBX.Integrations.Crm.HubSpot)
    Application.put_env(:qpbx, QPBX.Integrations.Crm.HubSpot, base: base)
    on_exit(fn -> Application.put_env(:qpbx, QPBX.Integrations.Crm.HubSpot, old || []) end)
    %{status: status}
  end

  test "off without the plan; saved, tested, removed; the API", %{conn: conn, status: status} do
    t = tenant_fixture()
    {conn, admin} = signed_in(conn, user_fixture(t, "tenant_admin"))
    s = Core.scope_for(admin)

    {:ok, _view, html} = live(conn, ~p"/app/crm")
    assert html =~ "Your plan does not include CRM links"

    {:ok, _} = Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{"crm" => true}}, @actor)
    {:ok, view, html} = live(conn, ~p"/app/crm")
    assert html =~ "Not connected."

    Agent.update(status, fn _ -> 401 end)
    html = view |> form("#crm-form", crm: %{token: "pat-bad"}) |> render_submit()
    assert html =~ "was refused: HTTP 401: no"

    Agent.update(status, fn _ -> 200 end)
    view |> form("#crm-form", crm: %{token: "pat-good"}) |> render_submit()
    html = render(view)
    assert html =~ "Connected: outside calls are logged." and not (html =~ "pat-good")

    view |> element("#test-crm") |> render_click()
    assert has_element?(view, "#test-ok")

    {:ok, _, token} = Core.create_api_key(s, %{name: "k", scopes: ~w(read write)}, @actor)
    api = fn -> build_conn() |> put_req_header("authorization", "Bearer " <> token) end

    assert %{"data" => %{"provider" => "hubspot", "key_set" => true, "enabled" => true} = d} =
             api.() |> get("/v1/crm/hubspot") |> json_response(200)

    refute Map.has_key?(d, "token")
    assert %{"data" => []} = api.() |> get("/v1/crm/hubspot/calls") |> json_response(200)
    assert api.() |> post("/v1/crm/hubspot/test") |> response(204)

    assert %{"data" => %{"enabled" => false}} =
             api.() |> put("/v1/crm/hubspot", %{enabled: false}) |> json_response(200)

    Agent.update(status, fn _ -> 403 end)
    assert api.() |> post("/v1/crm/hubspot/test") |> json_response(502)

    view |> element("#remove-crm") |> render_click()
    assert render(view) =~ "Not connected."
    assert api.() |> get("/v1/crm/hubspot") |> json_response(404)

    {:ok, _} = Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{}}, @actor)

    assert %{"error" => %{"code" => "not_in_plan"}} =
             api.() |> put("/v1/crm/hubspot", %{key: "x"}) |> json_response(422)
  end
end
