defmodule QPBX.Web.DashboardTest do
  @moduledoc "The dashboards: the numbers at a glance, each card opening its page."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Notify}

  @actor {:system, "test"}

  test "a tenant admin's dashboard: users, extensions, alerts; each card links to its page",
       %{conn: conn} do
    t = tenant_fixture()
    admin = user_fixture(t, "tenant_admin", %{name: "Dana Levi"})
    s = Core.scope_for(admin)
    for n <- ~w(101 102), do: {:ok, _} = Core.create_extension(s, %{number: n, name: n}, @actor)

    {:ok, _} =
      Notify.raise_alert(%{
        kind: "fraud_block",
        key: "f:1",
        tenant_id: t.id,
        title: "Calls blocked",
        message: "x"
      })

    {conn, _} = signed_in(conn, admin)
    {:ok, view, html} = live(conn, ~p"/app")
    assert html =~ "Hello, Dana"
    assert view |> element("#stat-users") |> render() =~ ~r/>\s*1\s*</
    assert view |> element("#stat-online") |> render() =~ "2 extensions"
    alerts = view |> element("#stat-alerts") |> render()
    assert alerts =~ "1 critical" and alerts =~ "border-error"
    assert view |> element("#recent-alerts") |> render() =~ "Calls blocked"

    assert view
           |> element("#stat-calls")
           |> render_click()
           |> follow_redirect(conn, ~p"/app/calls")
  end

  test "a tenant user's dashboard: their extension, voicemail and notifications", %{conn: conn} do
    t = tenant_fixture()
    {conn, _} = signed_in(conn, user_fixture(t, "tenant_user"))
    {:ok, view, _} = live(conn, ~p"/app")
    assert has_element?(view, "#stat-extension")
    refute has_element?(view, "#stat-users")

    assert view
           |> element("#stat-notifications")
           |> render_click()
           |> follow_redirect(conn, ~p"/app/notifications")
  end

  test "the platform dashboard: tenants, health and alerts; the tenants list moved to /platform/tenants",
       %{conn: conn} do
    tenant_fixture()
    {conn, _} = signed_in(conn, platform_admin_fixture())
    {:ok, view, html} = live(conn, ~p"/platform")
    assert html =~ "Platform overview"
    assert has_element?(view, "#stat-health")
    assert has_element?(view, "#health")

    # Numbers without a page behind them are not links.
    assert has_element?(view, "div#stat-live") and has_element?(view, "div#stat-online")
    refute has_element?(view, "a#stat-live")

    assert view
           |> element("#stat-tenants")
           |> render_click()
           |> follow_redirect(conn, ~p"/platform/tenants")
  end

  test "the first steps lead to an extension, and are gone once there is one", %{conn: conn} do
    {conn, _} = signed_in(conn, platform_admin_fixture())
    {:ok, view, _} = live(conn, ~p"/platform")
    assert has_element?(view, "#first-step-1 a[href='/platform/plans/new']")
    refute has_element?(view, "#first-step-2 a")
    refute has_element?(view, "#first-step-3 a")

    t = tenant_fixture()
    send(view.pid, :refresh)
    refute has_element?(view, "#first-step-1 a")
    refute has_element?(view, "#first-step-2 a")
    assert has_element?(view, "#first-step-3 a[href='/platform/tenants']")

    s = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, _} = Core.create_extension(s, %{number: "100", name: "Front desk"}, @actor)
    send(view.pid, :refresh)
    refute has_element?(view, "#first-steps")
  end

  test "the health page: every check with what it checks, its result; check now", %{conn: conn} do
    {conn, _} = signed_in(conn, platform_admin_fixture())
    {:ok, view, html} = live(conn, ~p"/platform/health")
    assert html =~ "Server health"
    assert has_element?(view, "#component-postgres", "The database answers a query.")
    assert has_element?(view, "#component-disk", "Free space")
    html = view |> element("#check-now") |> render_click()
    assert html =~ "Checked just now."
    assert has_element?(view, "#component-postgres", "OK")
  end

  test "a light theme chosen by hand wins over a dark system: dark's rule comes first" do
    css = File.read!("assets/css/app.css")
    {dark, _} = :binary.match(css, ~s(name: "dark";))
    {light, _} = :binary.match(css, ~s(name: "light";))
    assert dark < light
  end
end
