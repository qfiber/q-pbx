defmodule QPBX.Notify.AlertEmailsTest do
  @moduledoc "How many emails about alerts an address gets, and who sees to whom they went (`QPBX.Notify.Alerts.Delivery`, `Inbox`)."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Notify, Repo}
  alias QPBX.Notify.Alerts.Notification

  @actor {:system, "t"}

  setup do
    t = tenant_fixture()
    admin = user_fixture(t, "tenant_admin")
    %{t: t, admin: admin, boss: platform_admin_fixture(), scope: Core.scope_for(admin)}
  end

  defp raised(t, kind, key) do
    {:ok, alert} =
      Notify.raise_alert(%{kind: kind, key: key, tenant_id: t && t.id, title: key, message: "m"})

    alert
  end

  defp recipient(scope, address) do
    attrs = %{"kind" => "email", "address" => address, "categories" => ~w(security health usage)}
    {:ok, channel, _} = Notify.create_alert_channel(scope, attrs, @actor)
    channel
  end

  defp emails(address, status \\ "pending") do
    Repo.all(
      from n in Notification,
        where: n.channel == "email" and n.address == ^address and n.status == ^status,
        order_by: n.inserted_at
    )
  end

  test "a company's alerts, another's and the platform's are counted by themselves", %{t: t} do
    boss = platform_admin_fixture(%{email: "shared@example.com"})
    for n <- 1..61, do: raised(t, "unusual_activity", "u#{n}")
    assert length(emails(boss.email)) == 60

    raised(tenant_fixture(), "unusual_activity", "u")
    raised(nil, "service_down", "health:db")
    assert length(emails(boss.email)) == 62
  end

  test "emails to the platform's people and to a company's recipients are counted apart", %{
    t: t,
    scope: scope
  } do
    recipient(scope, "Shared@example.com")
    for n <- 1..61, do: raised(t, "limit_reached", "l#{n}")
    assert length(emails("Shared@example.com")) == 60

    boss = platform_admin_fixture(%{email: "shared@example.com"})
    recipient(Core.scope_for(boss), "SHARED@example.com")
    raised(t, "unusual_activity", "u")
    assert length(emails("Shared@example.com")) == 60
    assert [sent] = emails(boss.email)
    assert [channel] = emails("SHARED@example.com")

    # Sent again, each counts where it did.
    for n <- [sent, channel],
        do: assert({:ok, _} = Notify.resend_notification(Core.scope_for(boss), n.id, boss))

    [last | _] = emails("Shared@example.com")
    assert Notify.resend_notification(scope, last.id, boss) == {:error, :too_many_emails}
  end

  test "all companies' together have a bound, which holds up none of the platform's own", %{
    t: t,
    boss: boss
  } do
    alert = raised(t, "unusual_activity", "u")
    [sent] = emails(boss.email)
    row = sent |> Map.take(Notification.__schema__(:fields)) |> Map.drop([:id, :ack_token_hash])
    Repo.insert_all(Notification, for(_ <- 1..599, do: Map.put(row, :id, Ecto.UUID.generate())))
    assert alert.id == sent.alert_id

    raised(tenant_fixture(), "unusual_activity", "u")
    assert [%{reason: "rate_cap"}] = emails(boss.email, "skipped")
    raised(nil, "service_down", "health:db")
    assert length(emails(boss.email)) == 601
  end

  test "one is sent again only while the address has emails left", %{
    conn: conn,
    t: t,
    admin: admin,
    scope: scope
  } do
    alert = raised(t, "limit_reached", "l")
    [n] = emails(admin.email)
    for _ <- 1..59, do: {:ok, _} = Notify.resend_notification(scope, n.id, admin)
    assert Notify.resend_notification(scope, n.id, admin) == {:error, :too_many_emails}
    assert length(emails(admin.email)) == 60

    token = api_token_fixture(scope, ["write"])

    assert %{
             "error" => %{
               "code" => "too_many_emails",
               "message" => "This address already got" <> _
             }
           } =
             conn
             |> put_req_header("authorization", "Bearer " <> token)
             |> post("/v1/notifications/#{n.id}/resend")
             |> json_response(429)

    {:ok, view, _} = conn |> signed_in_conn(admin) |> live(~p"/app/alerts")
    view |> element("#open-#{alert.id}") |> render_click()
    assert view |> element("#resend-#{n.id}") |> render_click() =~ "already got its alert emails"
  end

  test "a company and a reseller see and send again only what went to their own", %{
    t: t,
    admin: admin,
    boss: boss,
    scope: scope
  } do
    {reseller, helper} = reseller_admin_fixture()
    t |> Ecto.Changeset.change(reseller_id: reseller.id) |> Repo.update!()
    recipient(scope, "it@example.com")
    recipient(Core.scope_for(boss), "noc@example.com")
    alert = raised(t, "unusual_activity", "u")

    seen = fn scope ->
      scope
      |> Notify.list_alert_deliveries(alert.id)
      |> Enum.map(&(&1.address || &1.account_id))
      |> Enum.sort()
    end

    own = [admin.email, admin.id, "it@example.com"]
    all = own ++ [boss.email, boss.id, helper.id, "noc@example.com"]
    assert seen.(scope) == Enum.sort(own)
    assert seen.(Core.scope_for(helper)) == Enum.sort([helper.id | own])
    assert seen.(Core.scope_for(boss)) == Enum.sort(all)

    for address <- [boss.email, "noc@example.com"], [n] = emails(address) do
      assert Notify.resend_notification(scope, n.id, admin) == {:error, :not_found}

      assert Notify.resend_notification(Core.scope_for(helper), n.id, helper) ==
               {:error, :not_found}

      assert {:ok, _} = Notify.resend_notification(Core.scope_for(boss), n.id, boss)
    end
  end
end
