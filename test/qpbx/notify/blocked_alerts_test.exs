defmodule QPBX.Notify.BlockedAlertsTest do
  @moduledoc "When alerts about blocked addresses are over (`QPBX.Notify.Alerts.resolve_blocked/0`)."
  use QPBX.DataCase, async: false
  use Oban.Testing, repo: QPBX.Repo
  import QPBX.Fixtures
  alias QPBX.{Core, Events, Notify}
  alias QPBX.Events.{EdgeBanned, LoginAlert}
  alias QPBX.Notify.Alerts.{Alert, Blocked, Notification}
  alias QPBX.Notify.Sources

  @moduletag :capture_log

  defp run(event),
    do: for({:raise, attrs} <- Sources.actions(event), do: {:ok, _} = Notify.raise_alert(attrs))

  defp banned, do: run(%EdgeBanned{ip: "192.0.2.1", reason: "flood", at: DateTime.utc_now()})
  defp states, do: Map.new(Repo.all(Alert), &{&1.key, &1.state})
  defp sweep, do: :ok = perform_job(Blocked, %{})

  defp last_seen(hours),
    do: Repo.update_all(Alert, set: [updated_at: DateTime.add(DateTime.utc_now(), -hours, :hour)])

  test "a blocked sign-in address is over when its block ends, and people hear of it" do
    boss = platform_admin_fixture()
    Events.subscribe(LoginAlert)
    for _ <- 1..5, do: Core.login_failed({203, 0, 113, 7})
    assert_receive {:event, %LoginAlert{kind: "ip_blocked", until: %DateTime{} = until} = e}
    assert {:blocked, ^until} = Core.login_check({203, 0, 113, 7})
    run(e)
    last_seen(30)
    sweep()
    assert states() == %{"portal_ip:203.0.113.7" => "open"}

    # Blocked again meanwhile: as long as that one lasts.
    run(%{e | until: DateTime.add(DateTime.utc_now(), 60)})
    sweep()
    assert states() == %{"portal_ip:203.0.113.7" => "open"}
    run(%{e | until: DateTime.add(DateTime.utc_now(), -1)})
    sweep()
    sweep()
    assert states() == %{"portal_ip:203.0.113.7" => "resolved"}

    assert ["raised", "resolved"] =
             Repo.all(
               from n in Notification,
                 where: n.account_id == ^boss.id and n.channel == "portal",
                 order_by: n.inserted_at,
                 select: n.event
             )
  end

  test "others are over a day after the last repeat, also acknowledged; other kinds never" do
    banned()

    {:ok, a} =
      Notify.raise_alert(%{kind: "brute_force", key: "sip_auth:x", title: "x", message: "m"})

    {:ok, _} = Notify.Alerts.acknowledge(a, "t")

    {:ok, _} =
      Notify.raise_alert(%{kind: "service_down", key: "health:db", title: "x", message: "m"})

    last_seen(23)
    sweep()
    refute "resolved" in Map.values(states())
    last_seen(25)
    banned()
    sweep()

    assert states() == %{
             "sip_attack" => "open",
             "sip_auth:x" => "resolved",
             "health:db" => "open"
           }
  end

  test "those left from before the upgrade end without a notice" do
    banned()
    last_seen(25)
    {:ok, _} = Notify.raise_alert(%{kind: "brute_force", key: "new", title: "x", message: "m"})
    told = Repo.aggregate(Notification, :count)
    # Known already when this run migrated the database.
    migration = Module.concat(QPBX.Repo.Migrations, "BlockedAlertsOver")
    file = "priv/repo/migrations/20270216090000_blocked_alerts_over.exs"
    Code.ensure_loaded?(migration) || Code.require_file(file)
    Repo.query!(migration.old_ones())
    assert states() == %{"sip_attack" => "resolved", "new" => "open"}
    assert Repo.aggregate(Notification, :count) == told
  end
end
