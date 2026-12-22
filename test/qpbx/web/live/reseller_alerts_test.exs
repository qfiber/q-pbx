defmodule QPBX.Web.ResellerAlertsTest do
  @moduledoc "A company's alerts reach its reseller's admins (R-7): the portal always, email where they ask for it; their bell, notifications page and API keys page."
  use QPBX.Web.ConnCase, async: false
  use Oban.Testing, repo: QPBX.Repo
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  import Swoosh.TestAssertions
  alias QPBX.{Core, Notify, Repo}
  alias QPBX.Notify.AlertEmail
  alias QPBX.Notify.Alerts.Notification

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

    {conn, admin} = signed_in(conn, admin)
    %{conn: conn, reseller: r, admin: admin, t: t}
  end

  defp raise_alert(t, kind \\ "fraud_block"),
    do:
      Notify.raise_alert(%{
        kind: kind,
        key: "k#{System.unique_integer()}",
        tenant_id: t && t.id,
        title: "Trouble",
        message: "M"
      })

  defp told(admin),
    do:
      Repo.all(from n in Notification, where: n.account_id == ^admin.id, select: n.channel)
      |> Enum.sort()

  test "in the portal by default, by email once asked for, also when mandatory", %{
    t: t,
    admin: admin,
    reseller: r
  } do
    {_, stranger} = reseller_admin_fixture()

    :ok =
      Notify.set_mandatory_categories(
        Core.scope_for(platform_admin_fixture()),
        ["security"],
        @actor
      )

    {:ok, _} = raise_alert(t)
    {:ok, _} = raise_alert(nil, "backup_failed")
    {:ok, _} = raise_alert(tenant_fixture())
    assert told(admin) == ["portal"]
    assert told(stranger) == []

    {:ok, _} =
      Notify.save_my_preference(admin, %{channels: %{"security" => ["portal", "email"]}})

    {:ok, _} = raise_alert(t)
    assert told(admin) == ["email", "portal", "portal"]

    n =
      Repo.one!(from n in Notification, where: n.account_id == ^admin.id and n.channel == "email")

    job = Enum.find(all_enqueued(worker: AlertEmail), &(&1.args["notification_id"] == n.id))
    assert :ok = perform_job(AlertEmail, job.args)
    assert_email_sent(fn m -> assert m.subject =~ "Dental: Trouble" end)

    {:ok, _} = Core.suspend(r, @actor)
    {:ok, _} = raise_alert(t)
    assert length(told(admin)) == 3
  end

  test "the bell and the page, which names the organization; acknowledged there", %{
    conn: conn,
    t: t,
    admin: admin
  } do
    {:ok, view, _} = live(conn, ~p"/reseller/notifications")
    {:ok, a} = raise_alert(t)
    {:ok, foreign} = raise_alert(tenant_fixture())
    assert Notify.unread_count(admin) == 1

    {:ok, view2, html} = live(conn, ~p"/reseller/notifications")
    assert html =~ "Dental" and has_element?(view, "#bell")
    [n] = Notify.list_notifications(admin)
    assert has_element?(view2, "#pref-security-portal[checked]")
    refute has_element?(view2, "#pref-security-email[checked]")

    view2 |> element("#ack-#{n.id}") |> render_click()
    assert Repo.reload!(a).state == "acknowledged"
    render_click(view2, "acknowledge", %{"id" => foreign.id})
    assert Repo.reload!(foreign).state == "open"
  end

  test "an API key made on its page is the reseller's", %{conn: conn, admin: admin, reseller: r} do
    {:ok, _, [code | _]} = Core.first_recovery_codes(admin)
    {:ok, view, _} = live(conn, ~p"/reseller/api-keys")
    assert has_element?(view, "#x-tenant-hint")

    view
    |> form("#api-key-form",
      api_key: %{
        name: "Billing",
        scopes: ["read"],
        current_password: password(),
        current_code: code
      }
    )
    |> render_submit()

    assert [%{name: "Billing", reseller_id: rid, tenant_id: nil}] =
             Core.list_api_keys(Core.scope_for(admin))

    assert rid == r.id
  end
end
