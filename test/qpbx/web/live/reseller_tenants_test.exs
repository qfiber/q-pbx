defmodule QPBX.Web.ResellerTenantsTest do
  @moduledoc "The reseller's pages (R-2): its organizations made, changed, suspended and deleted; its admins; its audit log; nobody else's organization."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  setup %{conn: conn} do
    plan = plan_fixture()
    {r, admin} = reseller_admin_fixture(%{plan_ids: [plan.id], max_extensions: 7})
    {:ok, _} = Core.finish_reseller_onboarding(r, admin)
    {conn, _} = signed_in(conn, admin)
    %{conn: conn, plan: plan, reseller: r, admin: admin}
  end

  test "an organization from start to end", %{conn: conn, plan: plan, reseller: r} do
    foreign = tenant_fixture(%{name: "Someone Else"})
    {:ok, view, html} = live(conn, ~p"/reseller/tenants/new")
    assert html =~ plan.name

    view
    |> form("#tenant-form",
      tenant: %{
        name: "Dental",
        slug: "dental-r2",
        plan_id: plan.id,
        timezone: "Etc/UTC",
        admin_name: "Dana",
        admin_email: "dana@dental.test"
      }
    )
    |> render_submit()

    assert_patch(view, ~p"/reseller/tenants")
    html = render(view)
    assert html =~ "Dental" and not (html =~ "Someone Else")
    [t] = Core.reseller_tenants(r)

    {:ok, view, _} = live(conn, ~p"/reseller/tenants/#{t.id}")

    assert view
           |> form("#tenant-form", tenant: %{override_max_extensions: "99"})
           |> render_submit() =~ "can only be below"

    view
    |> form("#tenant-form", tenant: %{name: "Dental Two", override_max_extensions: "3"})
    |> render_submit()

    assert %{name: "Dental Two", limit_overrides: %{"max_extensions" => 3}} =
             Core.get_tenant!(t.id)

    view |> element("#tenant-suspend") |> render_click()
    assert has_element?(view, "#tenant-suspended")

    # The platform takes over the suspension while the page is open.
    {:ok, _} = t.id |> Core.get_tenant!() |> Core.suspend({:system, "test"})
    assert view |> element("#tenant-suspend") |> render_click() =~ "Your provider suspended"

    assert view |> form("#tenant-delete-form", delete: %{confirm: t.slug}) |> render_submit() =~
             "Your provider suspended"

    {:ok, _} = t.id |> Core.get_tenant!() |> Core.resume({:system, "test"})

    {:ok, _, html} = live(conn, ~p"/reseller/audit")
    assert html =~ "Dental" and not (html =~ "Someone Else")
    {:ok, _, html} = live(conn, ~p"/reseller")
    assert html =~ "0 of 7"

    assert_raise Ecto.NoResultsError, fn -> live(conn, ~p"/reseller/tenants/#{foreign.id}") end

    view |> form("#tenant-delete-form", delete: %{confirm: t.slug}) |> render_submit()
    assert_redirect(view, ~p"/reseller/tenants")
    assert Core.get_tenant(t.id) == nil
  end

  test "its admins: one invited and removed, never oneself or another reseller's", %{
    conn: conn,
    reseller: r,
    admin: me
  } do
    {_, other} = reseller_admin_fixture()
    {:ok, view, _} = live(conn, ~p"/reseller/admins")
    refute has_element?(view, "#remove-admin-#{me.id}")
    view |> form("#admin-form", admin: %{name: "Lee", email: "lee@r.test"}) |> render_submit()
    lee = Enum.find(Core.list_reseller_admins(r), &(&1.email == "lee@r.test"))
    view |> element("#remove-admin-#{lee.id}") |> render_click()
    for a <- [me, other], do: render_click(view, "remove_admin", %{"id" => a.id})
    assert [%{id: id}] = Core.list_reseller_admins(r)
    assert id == me.id
    assert Core.get_reseller_admin(other.id)
  end
end
