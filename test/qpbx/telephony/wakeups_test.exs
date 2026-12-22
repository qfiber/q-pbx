defmodule QPBX.Telephony.WakeupsTest do
  @moduledoc "Wake-up calls (#52): when they ring, their tries, snooze and failure, and their events."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Events.WakeupEvent
  alias QPBX.Telephony.{Cache, Wakeup, WakeupFlow, Wakeups}

  @actor {:system, "test"}

  setup do
    t = tenant_fixture(%{timezone: "Asia/Jerusalem"})
    scope = %Core.Scope{kind: :tenant, tenant_id: t.id}
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Room 101"}, @actor)
    QPBX.Events.subscribe(WakeupEvent)
    %{t: t, scope: scope, ext: ext}
  end

  test "the next time: today's until it passes, then tomorrow's; a time skipped by the clock change" do
    zone = "Asia/Jerusalem"
    # 05:00 in Jerusalem on 12 December (UTC+2).
    now = ~U[2026-12-12 03:00:00Z]
    assert Wakeups.next(~T[07:30:00], zone, now) == ~U[2026-12-12 05:30:00Z]
    assert Wakeups.next(~T[04:00:00], zone, now) == ~U[2026-12-13 02:00:00Z]
    assert Wakeups.next(~T[05:00:00], zone, now) == ~U[2026-12-13 03:00:00Z]
    # 27 March 2026: 02:00 becomes 03:00 in Israel; 02:30 does not exist that night.
    assert Wakeups.next(~T[02:30:00], zone, ~U[2026-03-26 23:00:00Z]) == ~U[2026-03-27 00:00:00Z]
  end

  test "set once, changed (one per extension), cancelled; another company's extension refused",
       %{scope: scope, ext: ext} do
    assert {:ok, w} = Wakeups.set(scope, ext.id, %{"at" => "07:30"}, @actor)
    assert w.at == ~T[07:30:00] and not w.daily and w.next_at != nil
    assert_receive {:event, %WakeupEvent{type: "set", extension: "101", wake_time: "07:30"}}

    assert {:ok, w2} = Wakeups.set(scope, ext.id, %{"at" => "06:15", "daily" => true}, @actor)
    assert w2.id == w.id and w2.daily
    assert [%Wakeup{at: ~T[06:15:00]}] = Wakeups.list(scope)
    assert {:error, %Ecto.Changeset{}} = Wakeups.set(scope, ext.id, %{"at" => "7:3"}, @actor)

    other = %Core.Scope{kind: :tenant, tenant_id: tenant_fixture().id}
    assert {:error, :not_found} = Wakeups.set(other, ext.id, %{"at" => "07:00"}, @actor)
    assert {:error, :not_found} = Wakeups.cancel(other, w.id, @actor)

    assert :ok = Wakeups.cancel(scope, w.id, @actor)
    assert_receive {:event, %WakeupEvent{type: "cancelled"}}
    assert Wakeups.list(scope) == []
  end

  test "tries: missed again in 5 minutes, the fourth missed fails; snoozed in 10; confirmed ends it",
       %{scope: scope, ext: ext} do
    {:ok, w} = Wakeups.set(scope, ext.id, %{"at" => "07:30"}, @actor)
    now = DateTime.add(w.next_at, 1)
    assert [%{id: id}] = Wakeups.due(now)

    for n <- 1..3 do
      w = Wakeups.calling(Repo.get!(Wakeup, id), now)
      assert w.tries == n and Wakeups.due(now) == []
      w = Wakeups.result(id, :missed, now)
      assert w.next_at == DateTime.add(now, 300) and w.calling_at == nil
      assert_receive {:event, %WakeupEvent{type: "missed", try: ^n}}
    end

    Wakeups.calling(Repo.get!(Wakeup, id), now)
    w = Wakeups.result(id, :missed, now)
    assert w.next_at == nil and w.last_result == "failed" and w.tries == 0
    assert_receive {:event, %WakeupEvent{type: "failed", try: 4}}

    # Set again, daily: snoozed, then confirmed moves it to tomorrow.
    {:ok, w} = Wakeups.set(scope, ext.id, %{"at" => "07:30", "daily" => true}, @actor)
    Wakeups.calling(w, now)
    w = Wakeups.result(id, :snoozed, now)
    assert w.next_at == DateTime.add(now, 600) and w.last_result == "snoozed"
    Wakeups.calling(w, now)
    # As the call process sends it: the clock's own time, with microseconds.
    w = Wakeups.result(id, :confirmed, DateTime.add(now, 123_456, :microsecond))
    assert w.last_result == "confirmed" and DateTime.diff(w.next_at, now) in 86_000..86_400
    # A result without an attempt ringing (late, after a cancel) changes nothing.
    assert Wakeups.result(id, :missed, now) == Repo.get!(Wakeup, id)
  end

  test "an attempt with no result is stale after its wait", %{scope: scope, ext: ext} do
    {:ok, w} = Wakeups.set(scope, ext.id, %{"at" => "07:30"}, @actor)
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    Wakeups.calling(w, now)
    assert Wakeups.stale(DateTime.add(now, 75)) == []
    assert [%{id: id}] = Wakeups.stale(DateTime.add(now, 76))
    assert id == w.id

    # Phones that ring longer are waited for longer.
    {:ok, _} = Core.save_call_settings(scope, %{wakeup_ring_seconds: 60}, @actor)
    Cache.clear()
    assert Wakeups.stale(DateTime.add(now, 90)) == []
    assert [_] = Wakeups.stale(DateTime.add(now, 91))
  end

  test "the company's tries and minutes between them", %{scope: scope, ext: ext} do
    {:ok, _} =
      Core.save_call_settings(scope, %{wakeup_tries: 2, wakeup_retry_minutes: 1}, @actor)

    {:ok, w} = Wakeups.set(scope, ext.id, %{"at" => "07:30"}, @actor)
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    Wakeups.calling(w, now)
    w = Wakeups.result(w.id, :missed, now)
    assert w.next_at == DateTime.add(now, 60)
    Wakeups.calling(w, now)
    assert Wakeups.result(w.id, :missed, now).last_result == "failed"
  end

  test "the company's snooze (#71)", %{scope: scope, ext: ext} do
    {:ok, _} = Core.save_call_settings(scope, %{wakeup_snooze_minutes: 25}, @actor)
    {:ok, w} = Wakeups.set(scope, ext.id, %{"at" => "07:30"}, @actor)
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    Wakeups.calling(w, now)
    assert Wakeups.result(w.id, :snoozed, now).next_at == DateTime.add(now, 25, :minute)
    assert {:error, _} = Core.save_call_settings(scope, %{wakeup_snooze_minutes: 61}, @actor)
  end

  test "digits typed on the phone: 0 cancels, HHMM a time" do
    assert WakeupFlow.parse("0") == :cancel
    assert WakeupFlow.parse("0730") == {:ok, ~T[07:30:00]}
    assert WakeupFlow.parse("2359") == {:ok, ~T[23:59:00]}

    for bad <- ["2400", "0760", "730", "", "07300", "ab12"],
        do: assert(WakeupFlow.parse(bad) == :error)
  end
end
