defmodule QPBX.Web.ResellerPortalTest do
  @moduledoc "A reseller admin inside a company (R-3): every admin page as its admin, named in its audit log as the provider; never another's company; its live calls and usage over all its companies."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.{Scope, Tenant}
  alias QPBX.Repo

  @actor {:system, "test"}

  setup %{conn: conn} do
    plan = plan_fixture()
    {r, admin} = reseller_admin_fixture(%{plan_ids: [plan.id]})
    {:ok, r} = Core.finish_reseller_onboarding(r, admin)

    {:ok, t} =
      Core.update_tenant(
        tenant_fixture(%{name: "Dental"}),
        %{plan_id: plan.id, reseller_id: r.id},
        @actor
      )

    {conn, _} = signed_in(conn, admin)

    %{
      conn: conn,
      reseller: r,
      admin: admin,
      tenant: t,
      scope: %Scope{kind: :tenant, tenant_id: t.id}
    }
  end

  defp open(conn, t), do: conn |> post(~p"/reseller/tenants/#{t.id}/open") |> recycle()

  test "every admin page of the company opens, its own pages do not", %{conn: conn, tenant: t} do
    assert redirected_to(get(conn, ~p"/app")) == ~p"/reseller"
    assert {:error, {:redirect, %{to: "/reseller"}}} = live(conn, ~p"/app/users")

    conn = open(conn, t)
    personal = ~w(/app/account /app/notifications /app/me)

    for %{verb: :get, path: "/app" <> _ = path, plug: Phoenix.LiveView.Plug} <-
          QPBX.Web.Router.__routes__(),
        not String.contains?(path, ":"),
        path not in personal do
      case live(conn, path) do
        {:ok, view, html} ->
          assert html =~ "acting-bar", path
          refute has_element?(view, "#bell"), path

        other ->
          flunk("#{path}: #{inspect(other)}")
      end
    end

    for path <- personal, do: assert({:error, {:redirect, _}} = live(conn, path))
    assert conn |> get(~p"/app/contacts/export") |> response(200)

    conn = delete(conn, ~p"/reseller/open")
    assert redirected_to(conn) == ~p"/reseller/tenants/#{t.id}"
    assert conn |> recycle() |> get(~p"/app") |> redirected_to() == ~p"/reseller"
  end

  test "a change shows in both audit logs, in the company's under the provider's name", c do
    {:ok, page, _} = live(c.conn, ~p"/reseller/tenants/#{c.tenant.id}")
    assert has_element?(page, "#open-portal")
    conn = open(c.conn, c.tenant)
    {:ok, view, _} = live(conn, ~p"/app/users")

    user = user_fixture(c.tenant)
    render_click(view, "sign_out", %{"id" => user.id})
    assert Core.reset_user_totp(c.scope, user.id, c.admin) == {:error, :not_allowed}

    {:ok, view, _} = live(conn, ~p"/app/audit")
    html = view |> element("#audit") |> render()
    assert html =~ "#{c.reseller.name} (your provider)" and html =~ "opened the portal of"
    refute html =~ c.admin.email

    # Nor through the API; the platform's admins neither.
    padmin = platform_admin_fixture()
    {:ok, _} = Core.update_tenant(Repo.get!(Tenant, c.tenant.id), %{name: "Dental 2"}, padmin)

    body =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> api_token_fixture(c.scope, ["read"]))
      |> get(~p"/v1/audit")
      |> response(200)

    assert body =~ c.reseller.name and body =~ "Platform admin"
    refute body =~ c.admin.email or body =~ padmin.email

    {:ok, view, _} = live(conn, ~p"/app/audit")
    refute render(view) =~ padmin.email

    log = Core.list_reseller_audit_logs(Core.scope_for(c.admin))

    assert Enum.any?(
             log,
             &(&1.action == "session.revoke_all" and &1.actor_id == c.admin.id and
                 &1.tenant_id == c.tenant.id)
           )
  end

  test "never another's company, and not one that moved away while its page is open", c do
    foreign = tenant_fixture()

    for id <- [foreign.id, "nonsense"] do
      conn = post(c.conn, ~p"/reseller/tenants/#{id}/open")
      assert redirected_to(conn) == ~p"/reseller/tenants"
      assert conn |> recycle() |> get(~p"/app") |> redirected_to() == ~p"/reseller"
    end

    conn = open(c.conn, c.tenant)
    {:ok, view, _} = live(conn, ~p"/app/users")
    user = user_fixture(c.tenant)
    {:ok, _} = Tenant |> Repo.get!(c.tenant.id) |> Core.update_tenant(%{reseller_id: nil}, @actor)
    render_click(view, "delete", %{"id" => user.id})
    assert_redirect(view, ~p"/reseller/login")
    assert Core.get_user(user.id)
    assert conn |> get(~p"/app") |> redirected_to() == ~p"/reseller"
  end

  test "live calls and the month's usage of its companies only", c do
    foreign = tenant_fixture(%{name: "Someone Else"})
    today = Date.utc_today()

    for {t, seconds} <- [{c.tenant, 600}, {foreign, 60}] do
      live_call_fixture(t.id, "+972500000001", "101")

      Core.with_tenant(t.id, fn ->
        Repo.insert_all("usage_daily", [
          %{
            tenant_id: Ecto.UUID.dump!(t.id),
            day: today,
            direction: "outbound",
            calls: 3,
            answered: 2,
            seconds: seconds
          }
        ])
      end)
    end

    {:ok, view, html} = live(c.conn, ~p"/reseller/calls")
    assert html =~ "Dental" and not (html =~ "Someone Else")
    refute has_element?(view, "[phx-click=hangup]")

    {:ok, view, html} = live(c.conn, ~p"/reseller/usage")
    assert html =~ "3 calls, 10 min" and not (html =~ "Someone Else")
    refute view |> element("#month-before") |> render_click() =~ "3 calls"

    csv = c.conn |> get(~p"/reseller/usage/export") |> response(200)
    assert csv =~ "Dental,#{c.tenant.slug},0,0,3,600,0,0,0,0"
    refute csv =~ "Someone Else"

    # The platform's: every organization, a reseller's or not, with what it has.
    {:ok, _} =
      Core.create_extension(
        %Scope{kind: :tenant, tenant_id: c.tenant.id},
        %{number: "101", name: "A"},
        @actor
      )

    admin = signed_in_conn(build_conn(), platform_admin_fixture())
    {:ok, view, html} = live(admin, ~p"/platform/usage")
    assert html =~ "Someone Else" and html =~ "3 calls, 10 min"
    assert has_element?(view, "#nav-usage")
    assert has_element?(view, "#usage a[href='/platform/tenants/#{c.tenant.id}']", "Dental")
    csv = admin |> get(~p"/platform/usage/export") |> response(200)
    assert csv =~ "Dental,#{c.tenant.slug},0,0,3,600,0,0,1,0" and csv =~ "Someone Else"
  end
end
