defmodule QPBX.Notify.SourcesTest do
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Events, Notify}

  alias QPBX.Events.{
    AgentChangeEvent,
    CallEvent,
    EdgeAlert,
    EdgeBanned,
    ExtensionRegistration,
    FaxMailForged,
    FraudAlert,
    HealthChanged,
    LimitReached,
    LoginAlert
  }

  alias QPBX.Events.{
    RecordingStorageChecked,
    TrunkStatusChanged,
    UsageSummary,
    UsageThresholdReached,
    VoicemailReceived,
    WakeupEvent,
    WebhookDeadLettered
  }

  alias QPBX.Edge.TrunkMonitor
  alias QPBX.Notify.Alerts.Alert
  alias QPBX.Notify.Sources
  alias QPBX.Telephony.{Usage, UsageAlerts}
  alias QPBX.Web.Health

  @actor {:system, "test"}
  @now DateTime.utc_now()

  setup do
    t = tenant_fixture()
    admin = user_fixture(t, "tenant_admin")
    %{t: t, admin: admin, padmin: platform_admin_fixture()}
  end

  # Runs an event's actions and returns the alerts it touched (by key).
  defp run(event) do
    for a <- Sources.actions(event) do
      case a do
        {:raise, attrs} -> {:ok, _} = Notify.raise_alert(attrs)
        {:resolve, tid, key} -> :ok = Notify.resolve_alert_key(tid, key)
      end
    end

    Repo.all(from a in Alert, order_by: [desc: a.updated_at])
  end

  defp alert(key),
    do: Repo.one(from a in Alert, where: a.key == ^key, order_by: [desc: a.inserted_at], limit: 1)

  describe "security" do
    test "failed SIP logins against a tenant's domain: that tenant's brute force; floods: a platform attack",
         %{t: t} do
      run(%EdgeBanned{
        ip: "203.0.113.9",
        port: 5060,
        reason: "auth failures",
        domain: t.sip_domain,
        at: @now
      })

      assert %{kind: "brute_force", category: "security", tenant_id: tid, severity: "warning"} =
               alert("sip_auth:203.0.113.9")

      assert tid == t.id

      # With the login that failed: the admin knows which device to stop.
      run(%EdgeBanned{
        ip: "203.0.113.10",
        port: 5060,
        reason: "auth failures",
        domain: t.sip_domain,
        login: "205-desk",
        at: @now
      })

      assert alert("sip_auth:203.0.113.10").message =~ "last as 205-desk"

      run(%EdgeBanned{ip: "198.51.100.1", reason: "flood", at: @now})
      run(%EdgeBanned{ip: "198.51.100.2", reason: "scanner", at: @now})

      assert %{kind: "sip_attack", tenant_id: nil, severity: "info", count: 2} =
               alert("sip_attack")
    end

    test "an office IP that would have been banned", %{} do
      run(%EdgeAlert{ip: "192.0.2.10", reason: "flood", at: @now})

      assert %{
               kind: "office_ip_limit",
               severity: "warning",
               title: "Office IP 192.0.2.10 would have been banned"
             } =
               alert("office_ip:192.0.2.10")
    end

    test "an email asking for a fax in an allowed sender's name: the tenant's admins", %{t: t} do
      event = %FaxMailForged{tenant_id: t.id, sender: "a@b.test", ip: "192.0.2.1", at: @now}
      run(event)
      run(event)

      assert %{kind: "fax_mail_forged", severity: "warning", count: 2, tenant_id: tid} =
               alert("fax_mail:a@b.test")

      assert tid == t.id
    end

    test "fraud: a block is critical for the tenant; other rules are unusual activity", %{t: t} do
      run(%FraudAlert{
        tenant_id: t.id,
        rule: "international_spike",
        detail: "12 calls in 10 min",
        blocked: true,
        at: @now
      })

      assert %{kind: "fraud_block", severity: "critical"} = alert("fraud:international_spike")

      run(%FraudAlert{
        tenant_id: t.id,
        rule: "quiet_hours",
        detail: "a call at 03:00",
        blocked: false,
        at: @now
      })

      assert %{kind: "unusual_activity"} = alert("unusual:quiet_hours")
    end

    test "portal logins: new address and failed 2FA to the person (platform admins too); failures and blocks",
         %{t: t, admin: admin, padmin: padmin} do
      run(%LoginAlert{
        kind: "new_ip",
        account_type: "user",
        account_id: admin.id,
        tenant_id: t.id,
        ip: "203.0.113.50",
        at: @now
      })

      assert %{kind: "login_new_ip", state: "resolved"} =
               alert("login_ip:#{admin.id}:203.0.113.50")

      assert [%{alert: %{kind: "login_new_ip"}}] = Notify.list_notifications(admin)

      run(%LoginAlert{
        kind: "failed_2fa",
        account_type: "platform_admin",
        account_id: padmin.id,
        ip: "203.0.113.51",
        at: @now
      })

      assert [%{alert: %{kind: "failed_2fa"}}] = Notify.list_notifications(padmin)

      run(%LoginAlert{
        kind: "account_failures",
        account_type: "user",
        account_id: admin.id,
        tenant_id: t.id,
        detail: "5 failed logins",
        at: @now
      })

      assert %{kind: "brute_force", tenant_id: tid} = alert("portal_account:#{admin.id}")
      assert tid == t.id
      run(%LoginAlert{kind: "ip_blocked", ip: "203.0.113.52", detail: "1 h", at: @now})
      assert %{kind: "brute_force", tenant_id: nil} = alert("portal_ip:203.0.113.52")
    end

    test "Core reports a login from a new address and a wrong 2FA code", %{admin: admin} do
      Events.subscribe(LoginAlert)
      Core.create_session(admin, %{ip: "10.0.0.1"})
      refute_receive {:event, %LoginAlert{}}, 50
      Core.create_session(QPBX.Core.get_user(admin.id), %{ip: "10.0.0.1"})
      refute_receive {:event, %LoginAlert{}}, 50
      Core.create_session(QPBX.Core.get_user(admin.id), %{ip: "10.0.0.2"})
      assert_receive {:event, %LoginAlert{kind: "new_ip", ip: "10.0.0.2"}}

      Core.login_failed({10, 0, 0, 3}, admin, :totp)
      assert_receive {:event, %LoginAlert{kind: "failed_2fa", ip: "10.0.0.3"}}
      for _ <- 1..5, do: Core.login_failed({10, 0, 0, 4})
      assert_receive {:event, %LoginAlert{kind: "ip_blocked", ip: "10.0.0.4"}}
    end
  end

  describe "health" do
    test "a component down raises, back to ok resolves; trunk registrations are the trunk alerts' job",
         %{padmin: padmin} do
      run(%HealthChanged{
        component: "freeswitch",
        status: "error",
        detail: "event socket refused",
        at: @now
      })

      assert %{
               kind: "service_down",
               severity: "critical",
               state: "open",
               title: "FreeSWITCH is not answering"
             } = alert("health:freeswitch")

      assert [%{alert: %{kind: "service_down"}}] = Notify.list_notifications(padmin)
      run(%HealthChanged{component: "freeswitch", status: "ok", at: @now})

      # Kamailio answering with little shared memory left: said so, not "not answering".
      run(%HealthChanged{
        component: "kamailio",
        status: "error",
        detail: "low: 50 of 256 MB shared memory free",
        at: @now
      })

      assert %{title: "Kamailio is low on memory", severity: "critical"} =
               alert("health:kamailio")

      assert %{state: "resolved"} = alert("health:freeswitch")

      for {c, kind} <- [
            {"disk", "disk"},
            {"certificate", "certificate_expiring"},
            {"backups", "backup_failed"},
            {"oban_backlog", "queue_backlog"}
          ] do
        run(%HealthChanged{component: c, status: "warning", detail: "x", at: @now})
        assert %{kind: ^kind, severity: "warning"} = alert("health:#{c}")
      end

      # Emergency calls that may not go out (#60): critical, for platform admins.
      run(%HealthChanged{component: "emergency", status: "error", detail: "no route", at: @now})

      assert %{kind: "emergency_gap", category: "emergency", severity: "critical"} =
               alert("health:emergency")

      assert Sources.actions(%HealthChanged{
               component: "trunk_registrations",
               status: "error",
               at: @now
             }) == []
    end

    test "the health checker publishes a change only after it held two runs" do
      Events.subscribe(HealthChanged)
      s = %{told: %{}, pending: %{}}
      s = Health.changes(s, %{freeswitch: %{status: :ok, detail: "up"}})
      # The first ok after a start is published (it resolves an alert from before the restart).
      assert_receive {:event,
                      %HealthChanged{component: "freeswitch", status: "ok", previous: nil}}

      s = Health.changes(s, %{freeswitch: %{status: :ok, detail: "up"}})
      s = Health.changes(s, %{freeswitch: %{status: :error, detail: "down"}})
      refute_receive {:event, %HealthChanged{}}, 50
      s = Health.changes(s, %{freeswitch: %{status: :error, detail: "down"}})

      assert_receive {:event,
                      %HealthChanged{component: "freeswitch", status: "error", previous: "ok"}}

      s = Health.changes(s, %{freeswitch: %{status: :error, detail: "down"}})
      refute_receive {:event, %HealthChanged{}}, 50
      _ = Health.changes(s, %{freeswitch: %{status: :not_configured, detail: ""}})
      refute_receive {:event, %HealthChanged{}}, 50
    end

    test "a trunk down for two rounds raises; up again resolves; a shared trunk is the platform's",
         %{t: t} do
      Events.subscribe(TrunkStatusChanged)
      s = %{seen: %{}, told: %{}, streak: %{}, view: %{}}
      up = %{"tr1" => %{name: "Carrier", tenant_id: nil, up: true, reason: nil}}

      down = %{
        "tr1" => %{
          name: "Carrier",
          tenant_id: nil,
          up: false,
          reason: "no address answers OPTIONS"
        }
      }

      s = s |> TrunkMonitor.round_with(up) |> TrunkMonitor.round_with(up)
      refute_receive {:event, %TrunkStatusChanged{}}, 50
      s = TrunkMonitor.round_with(s, down)
      refute_receive {:event, %TrunkStatusChanged{}}, 50
      s = TrunkMonitor.round_with(s, down)
      assert_receive {:event, %TrunkStatusChanged{trunk_id: "tr1", up: false} = e}
      s = s |> TrunkMonitor.round_with(up) |> TrunkMonitor.round_with(up)
      assert_receive {:event, %TrunkStatusChanged{trunk_id: "tr1", up: true} = back}

      # Down, then deleted: the alert ends with the trunk.
      s = s |> TrunkMonitor.round_with(down) |> TrunkMonitor.round_with(down)
      assert_receive {:event, %TrunkStatusChanged{trunk_id: "tr1", up: false}}
      s = TrunkMonitor.round_with(s, %{})
      assert_receive {:event, %TrunkStatusChanged{trunk_id: "tr1", up: true, reason: "removed"}}
      assert s.told == %{}

      run(e)
      assert %{kind: "trunk_down", tenant_id: nil, state: "open"} = alert("trunk:tr1")
      run(back)
      assert %{state: "resolved"} = alert("trunk:tr1")

      run(%TrunkStatusChanged{
        trunk_id: "tr2",
        tenant_id: t.id,
        name: "Own",
        up: false,
        reason: "registration failed",
        at: @now
      })

      assert %{tenant_id: tid} = alert("trunk:tr2")
      assert tid == t.id
    end

    test "an alert raised before a restart is resolved by the first ok after it" do
      run(%HealthChanged{component: "kamailio", status: "error", detail: "refused", at: @now})
      assert %{state: "open"} = alert("health:kamailio")
      Events.subscribe(HealthChanged)
      _ = Health.changes(%{told: %{}, pending: %{}}, %{kamailio: %{status: :ok, detail: "up"}})
      assert_receive {:event, %HealthChanged{status: "ok"} = e}
      run(e)
      assert %{state: "resolved"} = alert("health:kamailio")
    end

    test "database connections dropped by a PostgreSQL restart are not a crash loop" do
      start_supervised!(Sources)
      crash = %{meta: %{crash_reason: :closed, initial_call: {DBConnection.Connection, :init, 1}}}
      for _ <- 1..5, do: QPBX.Notify.CrashWatch.log(crash, %{})
      :sys.get_state(Sources)
      refute alert("crash:DBConnection.Connection")
    end

    test "three crashes of one kind of process within 5 minutes: a crash loop" do
      start_supervised!(Sources)
      for _ <- 1..3, do: Sources.crashed("QPBX.Telephony.Call")
      :sys.get_state(Sources)
      assert %{kind: "crash_loop", severity: "critical"} = alert("crash:QPBX.Telephony.Call")
    end
  end

  describe "usage" do
    test "thresholds fire once each as minutes cross them, with what is left and the run-out", %{
      t: t
    } do
      plan = plan_fixture(%{outbound_minutes_per_month: 100, usage_thresholds: [80, 50, 100, 50]})
      {:ok, t} = Core.update_tenant(t, %{plan_id: plan.id}, @actor)
      assert Core.get_plan!(plan.id).usage_thresholds == [50, 80, 100]
      Events.subscribe(UsageThresholdReached)
      snap = Core.telephony_tenant(t.id)

      add = fn minutes ->
        Usage.add(t.id, "local", minutes * 60, DateTime.utc_now())
        UsageAlerts.after_call(snap, minutes * 60)
      end

      add.(40)
      refute_receive {:event, %UsageThresholdReached{}}, 50
      add.(45)
      assert_receive {:event, %UsageThresholdReached{percent: 50}}
      assert_receive {:event, %UsageThresholdReached{percent: 80, used: 85, allowed: 100} = u}
      refute_receive {:event, %UsageThresholdReached{}}, 50
      add.(1)
      refute_receive {:event, %UsageThresholdReached{}}, 50

      run(u)
      a = alert("usage:outbound_minutes_per_month:#{u.period_end}:80")
      assert %{kind: "usage_threshold", severity: "info", state: "resolved"} = a
      assert a.message =~ "85 of 100" and a.message =~ "15 minutes are left"

      add.(20)
      assert_receive {:event, %UsageThresholdReached{percent: 100} = full}
      run(full)

      assert %{severity: "critical", message: m} =
               alert("usage:outbound_minutes_per_month:#{full.period_end}:100")

      assert m =~ "emergency numbers still work"

      # A tenant's own thresholds win over the plan's.
      {:ok, t2} = Core.update_tenant(t, %{usage_thresholds: [10]}, @actor)
      assert Core.usage_thresholds(t2) == [10]
    end

    test "small allowances count minutes to a tenth", %{t: t} do
      plan = plan_fixture(%{outbound_minutes_per_month: 1, usage_thresholds: [50]})
      {:ok, t} = Core.update_tenant(t, %{plan_id: plan.id}, @actor)
      Events.subscribe(UsageThresholdReached)
      Usage.add(t.id, "local", 40, DateTime.utc_now())
      UsageAlerts.after_call(Core.telephony_tenant(t.id), 40)
      assert_receive {:event, %UsageThresholdReached{percent: 50, used: 0.7} = u}
      run(u)

      assert Repo.one(from a in Alert, where: a.kind == "usage_threshold").message =~
               "0.7 of 1 outbound minutes used this month (50%). 0.3 minutes are left"
    end

    test "limit reached, monthly summary", %{t: t} do
      run(%LimitReached{
        tenant_id: t.id,
        limit: "minutes_international_per_day",
        detail: "60 of 60 minutes",
        at: @now
      })

      assert %{kind: "limit_reached", severity: "critical"} =
               Repo.one(from a in Alert, where: a.kind == "limit_reached")

      run(%UsageSummary{
        tenant_id: t.id,
        month: "2026-10",
        totals: %{"outbound" => %{calls: 3, answered: 2, minutes: 9}},
        at: @now
      })

      assert %{kind: "usage_summary", message: "outbound: 3 calls, 2 answered, 9 minutes."} =
               alert("summary:2026-10")
    end
  end

  describe "recording storage" do
    defp storage(t, near, full, used, min_days \\ nil),
      do:
        run(%RecordingStorageChecked{
          tenant_id: t.id,
          tenant_name: t.name,
          near: near,
          full: full,
          used_bytes: used * 100_000_000,
          over_bytes: if(full == "yes", do: used * 100_000_000 - 999_000_000, else: 0),
          limit_bytes: 1_000_000_000,
          min_days: min_days,
          at: @now
        })

    test "told when nearly full and again when full, to the company and the platform", %{
      t: t,
      admin: admin
    } do
      platform = platform_admin_fixture()
      storage(t, "yes", "no", 8, 30)
      assert %{severity: "warning", state: "open", message: m} = alert("recording_storage")
      assert m =~ "8" and m =~ "0.2 GB are left" and m =~ "older than 30 days"
      # Still nearly full: the same alert, nobody told again.
      storage(t, "yes", "almost", 9, 30)
      assert [_] = Notify.list_notifications(admin)

      # A MB over is not "0 GB more".
      storage(t, "yes", "yes", 10, 30)
      assert %{severity: "critical", title: title} = full = alert("recording_storage_full")
      assert title =~ t.name and full.message =~ "0.1 GB more"
      assert [_, _] = Notify.list_notifications(admin)
      assert [_, _] = Notify.list_notifications(platform)

      storage(t, "yes", "almost", 10, 30)
      assert alert("recording_storage_full").state == "open"
      storage(t, "almost", "no", 7)
      assert alert("recording_storage_full").state == "resolved"
      assert alert("recording_storage").state == "open"
      storage(t, "no", "no", 1)
      assert alert("recording_storage").state == "resolved"
    end
  end

  describe "operations and personal" do
    test "a phone offline longer than the set time; back before it: nothing; back after: resolved",
         %{t: t, admin: admin} do
      old = Application.get_env(:qpbx, QPBX.Notify)
      Application.put_env(:qpbx, QPBX.Notify, offline_ms: 100)
      on_exit(fn -> Application.put_env(:qpbx, QPBX.Notify, old || []) end)
      start_supervised!(Sources)
      Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), Process.whereis(Sources))

      reg = fn type, device ->
        Events.publish(%ExtensionRegistration{
          type: type,
          reason: "expired",
          tenant_id: t.id,
          extension_id: Ecto.UUID.generate(),
          extension: "101",
          device: device,
          at: DateTime.utc_now()
        })
      end

      reg.("unregistered", "101-desk")
      reg.("registered", "101-desk")
      Process.sleep(200)
      assert alert("offline:101-desk") == nil

      reg.("unregistered", "101-desk")
      Process.sleep(250)
      assert %{kind: "device_offline", state: "open"} = alert("offline:101-desk")
      reg.("registered", "101-desk")
      :sys.get_state(Sources)
      assert %{state: "resolved"} = alert("offline:101-desk")

      # Its tenant deleted while it was away: no alert (and no error).
      reg.("unregistered", "102-desk")
      Repo.delete!(t)
      Process.sleep(250)
      assert alert("offline:102-desk") == nil
      _ = admin
    end

    test "a webhook given up", %{t: t} do
      run(%WebhookDeadLettered{
        tenant_id: t.id,
        endpoint_id: "e1",
        delivery_id: "d1",
        event_type: "call.ended",
        url: "https://x.test/h",
        at: @now
      })

      assert %{kind: "webhook_dead", category: "operations"} = alert("webhook:e1")
    end

    test "an AI agent's change waiting for approval; resolved once decided", %{t: t} do
      c = %AgentChangeEvent{
        type: "proposed",
        tenant_id: t.id,
        change_id: "c1",
        tool: "create_dial_rule",
        api_key_name: "agent",
        at: @now
      }

      run(c)
      assert %{kind: "agent_change", state: "open", message: m} = alert("agent_change:c1")
      assert m =~ "agent" and m =~ "create_dial_rule"
      run(%{c | type: "rejected"})
      assert %{state: "resolved"} = alert("agent_change:c1")
    end

    test "a wake-up call nobody confirmed; resolved by that extension's next confirmed", %{t: t} do
      w = %WakeupEvent{
        type: "failed",
        tenant_id: t.id,
        wakeup_id: "w1",
        extension_id: "e101",
        extension: "101",
        wake_time: "07:30",
        try: 4,
        at: @now
      }

      run(w)

      assert %{kind: "wakeup_failed", category: "operations", state: "open", title: title} =
               alert("wakeup:e101")

      assert title =~ "101"
      run(%{w | type: "missed"})
      run(%{w | type: "confirmed"})
      assert %{state: "resolved"} = alert("wakeup:e101")
    end

    test "missed calls and voicemail go to the user of the extension", %{t: t, admin: admin} do
      scope = Core.scope_for(admin)
      {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Dana"}, @actor)

      {:ok, dana} =
        Core.invite_user(
          scope,
          %{name: "Dana", email: "dana#{unique()}@x.test", extension_id: ext.id},
          @actor
        )

      run(%CallEvent{
        type: "missed",
        tenant_id: t.id,
        call_id: "c1",
        from: "+97250",
        extension_ids: [ext.id, Ecto.UUID.generate()],
        at: @now
      })

      assert [%{alert: %{kind: "missed_call", title: "Missed call from +97250"}}] =
               Notify.list_notifications(dana)

      run(%VoicemailReceived{
        tenant_id: t.id,
        voicemail_id: Ecto.UUID.generate(),
        extension_id: ext.id,
        caller_number: "+97250",
        duration: 7,
        at: @now
      })

      assert [%{alert: %{kind: "voicemail"}}, _] = Notify.list_notifications(dana)
      assert Notify.list_notifications(admin) == []
    end

    test "an emergency call alerts the company's admins, critical, with where and the call-back number",
         %{t: t, admin: admin} do
      run(%CallEvent{
        type: "emergency",
        tenant_id: t.id,
        call_id: "c9",
        from: "101",
        from_name: "Dana",
        to: "100",
        location: %{name: "HQ", address: "Herzl 10, Haifa, IL"},
        callback_number: "+97248000000",
        at: @now
      })

      assert %{
               kind: "emergency_call",
               category: "emergency",
               severity: "critical",
               title: title,
               message: m
             } =
               alert("emergency:c9")

      assert title == "Emergency call from 101 Dana"
      assert m =~ "emergency number 100"
      assert m =~ "HQ, Herzl 10, Haifa, IL"
      assert m =~ "+97248000000"
      assert [%{alert: %{kind: "emergency_call"}}] = Notify.list_notifications(admin)

      run(%CallEvent{
        type: "emergency",
        tenant_id: t.id,
        call_id: "c10",
        from: "102",
        to: "100",
        at: @now
      })

      assert alert("emergency:c10").message =~ "Location: unknown. Call-back number: none."
    end
  end
end
