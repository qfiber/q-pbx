defmodule QPBX.ReachTest do
  # The rules of a company's calls (#44).
  use QPBX.DataCase, async: false
  use Oban.Testing, repo: QPBX.Repo
  import QPBX.Fixtures
  alias QPBX.{Core, Reach}
  alias QPBX.Core.TimeCondition.Rule
  alias QPBX.Events.{ReachEvent, UsageThresholdReached}
  alias QPBX.Reach.{Call, Rules, Settings}
  alias QPBX.Telephony.{Admission, Cache, ReachDial, ReachPlacer}

  @actor {:system, "test"}
  @mobile "+972521234567"

  setup do
    plan = plan_fixture(%{features: %{"reach" => true}})
    t = tenant_fixture(%{plan_id: plan.id})
    scope = %Core.Scope{kind: :tenant, tenant_id: t.id}
    {:ok, ivr} = Core.create_ivr(scope, %{name: "Menu"}, @actor)
    Cache.clear()
    on_exit(&Cache.clear/0)
    %{t: t, plan: plan, scope: scope, ivr: ivr}
  end

  # Any time, unless a test says otherwise.
  defp settings(scope, attrs \\ %{}) do
    {:ok, s} = Reach.put_settings(scope, Map.merge(%{rules: []}, attrs), @actor)
    s
  end

  defp ask(c, number \\ @mobile, attrs \\ %{}) do
    attrs = Map.merge(%{"number" => number, "ivr_id" => c.ivr.id}, attrs)
    {:ok, call} = Reach.submit(c.scope, attrs, @actor)
    call
  end

  defp numbers(n), do: for(i <- 1..n, do: "+9725200000" <> String.pad_leading("#{i}", 2, "0"))
  defp get(call), do: Repo.get!(Call, call.id)
  defp handed, do: all_enqueued(worker: ReachDial) |> length()
  defp later(seconds), do: DateTime.add(DateTime.utc_now(), seconds)

  # What ReachDial tells of a call it rang.
  defp rang(call, outcome) do
    {:ok, _} = Reach.step(call.id, :placed)
    {:ok, call} = Reach.step(call.id, :ended, %{outcome: outcome, reason: "X"})
    call
  end

  describe "calling hours" do
    @hours %Settings{rules: [%Rule{days: [1, 2, 3, 4, 5], from: "09:00", to: "17:00"}]}

    test "on the clock of the person called: open now, or when they open next" do
      # A Wednesday, 15:30 UTC: 15:30 in London, 10:30 in New York, 00:30 on Thursday in Tokyo.
      now = ~U[2026-12-16 15:30:00Z]
      hours = &Rules.hours(@hours, [], &1, &2)
      assert hours.("Europe/London", now) == :open
      assert hours.("America/New_York", now) == :open
      assert hours.("Asia/Tokyo", now) == {:closed, ~U[2026-12-17 00:00:00Z]}
      # Friday evening: Monday morning.
      assert hours.("Europe/London", ~U[2026-12-18 17:00:00Z]) ==
               {:closed, ~U[2026-12-21 09:00:00Z]}

      # The clocks change on the night before (29 March 2026 in London): 9:00 there is 8:00 UTC.
      assert hours.("Europe/London", ~U[2026-03-27 18:00:00Z]) ==
               {:closed, ~U[2026-03-30 08:00:00Z]}
    end

    test "past midnight, at any time, and on holidays" do
      night = %Settings{rules: [%Rule{days: [5], from: "22:00", to: "02:00"}]}
      assert Rules.hours(night, [], "Etc/UTC", ~U[2026-12-19 01:00:00Z]) == :open

      any = %Settings{rules: []}
      day = [%{starts_on: ~D[2026-12-16], ends_on: ~D[2026-12-17]}]
      now = ~U[2026-12-16 12:00:00Z]
      assert Rules.hours(any, [], "Etc/UTC", now) == :open
      assert Rules.hours(any, day, "Etc/UTC", now) == {:closed, ~U[2026-12-18 00:00:00Z]}
      assert Rules.hours(%{any | use_holidays: false}, day, "Etc/UTC", now) == :open
      weeks = [%{starts_on: ~D[2026-12-01], ends_on: ~D[2026-12-31]}]
      assert Rules.hours(any, weeks, "Etc/UTC", now) == {:closed, nil}
    end

    test "the call's time zone wins, then the settings', then the company's" do
      t = %{timezone: "Asia/Jerusalem"}
      zone = &Rules.zone(%Call{time_zone: &1}, %Settings{time_zone: &2}, t)
      assert zone.("Asia/Tokyo", "Europe/Paris") == "Asia/Tokyo"
      assert zone.(nil, "Europe/Paris") == "Europe/Paris"
      assert zone.(nil, nil) == "Asia/Jerusalem"
    end

    test "outside them a call waits, and is placed when they open; or is refused", c do
      # Open for one hour, from two hours ahead.
      from = later(7200) |> DateTime.truncate(:second) |> Map.put(:second, 0)
      hhmm = &Calendar.strftime(&1, "%H:%M")

      rule = %{
        days: [1, 2, 3, 4, 5, 6, 7],
        from: hhmm.(from),
        to: hhmm.(DateTime.add(from, 3600))
      }

      hours = %{rules: [rule], time_zone: "Etc/UTC"}
      settings(c.scope, hours)
      QPBX.Events.subscribe(ReachEvent)

      call = ask(c)
      assert %{status: "waiting", due_at: ^from} = call
      ReachPlacer.tick(DateTime.utc_now())
      assert handed() == 0
      ReachPlacer.tick(DateTime.add(from, 1))
      assert handed() == 1 and get(call).due_at == nil

      # Later than it may wait.
      settings(c.scope, Map.merge(hours, %{max_wait_hours: 1}))
      assert %{status: "done", outcome: "refused", reason: "outside_hours"} = ask(c)
      assert_receive {:event, %ReachEvent{type: "ended", outcome: "refused"}}

      settings(c.scope, Map.merge(hours, %{max_wait_hours: 24, outside_hours: "refuse"}))
      assert %{outcome: "refused", reason: "outside_hours"} = ask(c)

      # The hours changed while it waited.
      settings(c.scope, Map.merge(hours, %{outside_hours: "wait"}))
      waiting = ask(c, "+972521111111")
      settings(c.scope, Map.merge(hours, %{outside_hours: "refuse"}))

      Repo.update!(
        Ecto.Changeset.change(waiting, due_at: later(-5) |> DateTime.truncate(:second))
      )

      ReachPlacer.tick(DateTime.utc_now())
      assert %{outcome: "refused", reason: "outside_hours"} = get(waiting)
    end
  end

  test "pacing: so many at once, so many a minute; the rest wait their turn", c do
    settings(c.scope, %{at_once: 2, per_minute: 3})
    calls = Enum.map(numbers(5), &ask(c, &1))
    now = DateTime.utc_now()
    ReachPlacer.tick(now)
    ReachPlacer.tick(now)
    assert handed() == 2

    # One ends: one more, which makes three this minute.
    rang(hd(calls), :no_answer)
    ReachPlacer.tick(now)
    assert handed() == 3
    for call <- Enum.slice(calls, 1, 2), do: rang(call, :no_answer)
    ReachPlacer.tick(now)
    assert handed() == 3
    ReachPlacer.tick(DateTime.add(now, 61))
    assert handed() == 5
    assert Enum.all?(calls, &(get(&1).due_at == nil))
  end

  test "never past its reseller's calls at once, in a cell its share of them", c do
    attrs = %{name: "R", slug: "reseller-r", plan_ids: [c.plan.id], max_concurrent_calls: 2}
    {:ok, r} = Core.create_reseller(attrs, @actor)
    {:ok, _} = Core.update_tenant(c.t, %{reseller_id: r.id}, @actor)
    Cache.clear()
    settings(c.scope)
    for n <- numbers(3), do: ask(c, n)
    Admission.join({:reseller, r.id})
    :ok = QPBX.Telephony.put_call_shares(%{r.id => 1})
    ReachPlacer.tick(DateTime.utc_now())
    assert handed() == 0
    # The cell asks its directory for more, though no call was refused.
    assert QPBX.Telephony.reseller_refused?(r.id)
    :ok = QPBX.Telephony.put_call_shares(%{r.id => nil})
    ReachPlacer.tick(DateTime.utc_now())
    assert handed() == 1
  end

  test "never past the plan's lines; a call the last line was taken from waits again", c do
    {:ok, _} = Core.update_plan(c.plan, %{max_concurrent_calls_outbound: 1}, @actor)
    Cache.clear()
    settings(c.scope)
    [a, b] = Enum.map(numbers(2), &ask(c, &1))
    Admission.join({:out, c.t.id})
    ReachPlacer.tick(DateTime.utc_now())
    assert handed() == 0
    Admission.leave({:out, c.t.id})
    ReachPlacer.tick(DateTime.utc_now())
    assert handed() == 1

    taken = Enum.find([get(a), get(b)], &(&1.due_at == nil))
    :ok = Reach.put_back(taken.id)
    assert %{status: "waiting", tried_at: [], due_at: %DateTime{}} = get(taken)
  end

  test "one number: no more than the company's most in its period, every try counted", c do
    settings(c.scope, %{calls_per_number: 2, per_number_hours: 5})
    for _ <- 1..2, do: ask(c)
    late = ask(c)
    ReachPlacer.tick(DateTime.utc_now())
    assert handed() == 2
    assert %{status: "done", outcome: "refused", reason: "number_limit", tried_at: []} = get(late)
    # Asked for now: refused at once. Another number, or no limit: not.
    assert %{outcome: "refused", reason: "number_limit"} = ask(c)
    assert %{status: "waiting"} = ask(c, "+972529999999")
    settings(c.scope, %{calls_per_number: nil})
    assert %{status: "waiting"} = ask(c)

    # Out of the period.
    settings(c.scope, %{calls_per_number: 2})
    old = later(-6 * 3600) |> DateTime.truncate(:second)
    Repo.update_all(from(x in Call, where: x.tried_at != ^[]), set: [tried_at: [old]])
    assert %{status: "waiting"} = ask(c)
  end

  test "tried again after the outcomes chosen, so many times, so far apart", c do
    settings(c.scope, %{
      retries: 2,
      retry_minutes: 10,
      retry_outcomes: ["busy"],
      calls_per_number: 2
    })

    QPBX.Events.subscribe(ReachEvent)
    call = ask(c)
    ReachPlacer.tick(DateTime.utc_now())

    assert %{status: "waiting", outcome: "busy", tried_at: [_], ended_at: nil} =
             call = rang(call, :busy)

    assert DateTime.diff(call.due_at, DateTime.utc_now()) in 595..600
    ReachPlacer.tick(later(300))
    assert handed() == 1
    ReachPlacer.tick(later(601))
    assert handed() == 2
    refute_received {:event, %ReachEvent{type: "ended"}}

    # The number's most is reached: its last try's outcome is the result.
    rang(call, :busy)
    ReachPlacer.tick(later(1300))

    assert %{status: "done", outcome: "busy", reason: "number_limit", tried_at: [_, _]} =
             ended = get(call)

    assert ended.tried_outcomes == ["busy", "busy"]

    assert_received {:event, %ReachEvent{type: "ended", outcome: "busy"}}

    # Not an outcome chosen, or answered: over.
    other = ask(c, "+972522222222")
    ReachPlacer.tick(DateTime.utc_now())
    assert %{status: "done", outcome: "no_answer"} = rang(other, :no_answer)
  end

  test "numbers not to call again: refused with their own result, also while waiting", c do
    settings(c.scope)
    waiting = ask(c)
    {:ok, o} = Reach.add_opt_out(c.scope, %{"number" => "0521234567"}, "portal", @actor)
    assert %{number: @mobile, source: "portal"} = o
    assert {:ok, %{id: id}} = Reach.add_opt_out(c.scope, %{"number" => @mobile}, "api", @actor)
    assert id == o.id

    assert {:error, %{errors: [number: _]}} =
             Reach.add_opt_out(c.scope, %{"number" => "x"}, "api", @actor)

    assert %{status: "done", outcome: "opted_out"} = ask(c)
    ReachPlacer.tick(DateTime.utc_now())
    assert handed() == 0
    assert %{outcome: "opted_out", reason: "opted_out"} = get(waiting)

    # Another company's list is its own.
    other = %Core.Scope{kind: :tenant, tenant_id: tenant_fixture().id}
    assert Reach.list_opt_outs(other) == []
    assert {:error, :not_found} = Reach.remove_opt_out(other, o.id, @actor)
    {:ok, _} = Reach.remove_opt_out(c.scope, o.id, @actor)
    assert %{status: "waiting"} = ask(c)

    actions = Enum.map(Core.list_my_audit_logs(c.scope), & &1.action)
    assert Enum.count(actions, &(&1 == "reach.opt_out")) == 1
    assert "reach.opt_out_removed" in actions and "reach.settings" in actions
  end

  test "the plan's calls a month, with its alerts; a retry is the same call", c do
    attrs = %{reach_calls_per_month: 2, usage_thresholds: [50, 100]}
    {:ok, _} = Core.update_plan(c.plan, attrs, @actor)
    Cache.clear()
    settings(c.scope, %{retries: 1, retry_minutes: 1})
    QPBX.Events.subscribe(UsageThresholdReached)
    [a, _, late] = Enum.map(numbers(3), &ask(c, &1))
    ReachPlacer.tick(DateTime.utc_now())
    assert handed() == 2
    assert %{outcome: "refused", reason: "monthly_limit"} = get(late)

    for pct <- [50, 100],
        do:
          assert_receive(
            {:event,
             %UsageThresholdReached{limit: "reach_calls_per_month", percent: ^pct, used: 2} = u}
          ) && send(self(), {:told, u})

    assert_receive {:told, u}
    assert [{:raise, alert}] = QPBX.Notify.Sources.Usage.actions(u)
    assert inspect(alert) =~ "Reach calls used"

    rang(a, :busy)
    ReachPlacer.tick(later(70))
    assert handed() == 3
  end

  test "one waiting too long, or of a company without Reach any more, is refused", c do
    settings(c.scope, %{max_wait_hours: 1})
    late = ask(c)
    ReachPlacer.tick(later(3700))
    assert %{outcome: "refused", reason: "waited_too_long"} = get(late)

    gone = ask(c, "+972523333333")
    {:ok, _} = Core.update_plan(c.plan, %{features: %{}}, @actor)
    Cache.clear()
    ReachPlacer.tick(DateTime.utc_now())
    assert %{outcome: "refused", reason: "not_in_plan"} = get(gone)
    assert {:error, :no_reach} = Reach.put_settings(c.scope, %{}, @actor)
  end

  test "a test call rings an extension or the one test number, nothing else", c do
    {:ok, _} = Core.create_extension(c.scope, %{number: "101", name: "Desk"}, @actor)
    settings(c.scope)
    try_it = &Reach.submit(c.scope, %{number: &1, ivr_id: c.ivr.id, test: true}, @actor)

    assert {:ok, %{number: "101"}} = try_it.("101")
    assert {:error, %{errors: [number: {"is not an extension or" <> _, _}]}} = try_it.(@mobile)
    assert {:error, %{valid?: false}} = Reach.put_settings(c.scope, %{test_number: "x"}, @actor)

    assert %{test_number: @mobile} = settings(c.scope, %{test_number: "0521234567"})
    assert {:ok, %{number: @mobile}} = try_it.("0521234567")
    assert {:error, %{valid?: false}} = try_it.("+972529999999")
    assert %{number: "+972529999999"} = ask(c, "+972529999999")

    assert %{test_number: nil} = settings(c.scope, %{test_number: ""})
    assert {:error, %{valid?: false}} = try_it.(@mobile)
  end

  test "settings: defaults, the number shown, checks; the last hours can be removed", c do
    s = Reach.settings(c.scope)
    assert %{rules: [%{from: "09:00", to: "20:00"}], at_once: 5, retries: 0} = s
    # Saved with nothing said: the defaults, hours included.
    {:ok, _} = Reach.put_settings(c.scope, %{}, @actor)
    assert [%{from: "09:00"}] = Reach.settings(c.scope).rules
    form = %{"rules" => %{}, "rules_drop" => [""]}
    {:ok, _} = Reach.put_settings(c.scope, Map.put(form, "ring_seconds", "20"), @actor)
    assert %{rules: []} = Reach.settings(c.scope)
    settings(c.scope, %{rules: [%{days: [1], from: "09:00", to: "20:00"}]})

    drop = %{
      "rules" => %{"0" => %{"days" => ["1"], "from" => "09:00", "to" => "20:00"}},
      "rules_sort" => ["0"],
      "rules_drop" => ["", "0"]
    }

    {:ok, _} = Reach.put_settings(c.scope, drop, @actor)
    assert %{rules: [], ring_seconds: 20} = Reach.settings(c.scope)
    assert %{ring_seconds: 20} = ask(c)

    for bad <- [
          %{time_zone: "Mars"},
          %{at_once: 0},
          %{retry_outcomes: ["answered"]},
          %{from_number: "+97239990000"}
        ],
        do: assert({:error, %{valid?: false}} = Reach.put_settings(c.scope, bad, @actor))
  end
end
