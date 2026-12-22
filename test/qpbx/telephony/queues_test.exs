defmodule QPBX.Telephony.QueuesTest do
  @moduledoc "The queues' engine: who is offered a call, by strategy and agent state."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Telephony.{Cache, Calls, Queues}

  @actor {:system, "test"}

  setup do
    start_supervised!(Queues)
    Cache.clear()
    tenant = tenant_fixture()
    scope = Core.scope_for(user_fixture(tenant, "tenant_admin"))

    [a, b, c] =
      for n <- ~w(101 102 103) do
        {:ok, e} = Core.create_extension(scope, %{number: n, name: "Agent #{n}"}, @actor)
        e.id
      end

    %{tenant: tenant, scope: scope, a: a, b: b, c: c}
  end

  defp queue(c, strategy, attrs \\ %{}) do
    {:ok, q} =
      Core.create_queue(
        c.scope,
        Map.merge(
          %{
            name: strategy,
            strategy: strategy,
            wrapup_seconds: 0,
            members: Enum.map([c.a, c.b, c.c], &%{extension_id: &1})
          },
          attrs
        ),
        @actor
      )

    q
  end

  # A stand-in call process: joins, reports its offers to the test, does what it is told.
  defp caller(q, tid) do
    test = self()

    pid =
      spawn_link(fn ->
        {:ok, _} = Queues.join(q, tid, %{caller: "0501234567"})
        loop(test, q)
      end)

    assert_receive {:offer, ^pid, agents}, 1_000
    {pid, agents}
  end

  defp loop(test, q) do
    receive do
      {:queue_offer, agents} -> send(test, {:offer, self(), agents})
      {:do, :answered, ext} -> Queues.answered(q.id, ext)
      {:do, :missed, why} -> Queues.missed(q.id, why)
      {:do, :choosing, on?} -> Queues.choosing(q.id, on?)
      {:do, :in_use, ext} -> Calls.mark_in_use(ext)
      :standing -> send(test, {:standing, self(), Queues.standing(q.id)})
      :hang_up -> exit(:normal)
    end

    loop(test, q)
  end

  defp waiting_caller(q, tid) do
    test = self()
    pid = spawn_link(fn -> {:ok, _} = Queues.join(q, tid, %{}) && loop(test, q) end)
    refute_receive {:offer, ^pid, _}, 200
    pid
  end

  defp standing(pid) do
    send(pid, :standing)
    assert_receive {:standing, ^pid, standing}, 1_000
    standing
  end

  defp sync, do: Queues.status(Ecto.UUID.generate())

  test "longest idle: the queue's order first; an agent not answering goes to the back", c do
    q = queue(c, "longest_idle")
    {p1, [a]} = caller(q, c.tenant.id)
    assert a == c.a
    send(p1, {:do, :missed, :no_answer})
    sync()
    # p1 waits 3 seconds before its next offer; a new caller gets the agent idle longest.
    {_p2, [b]} = caller(q, c.tenant.id)
    assert b == c.b
  end

  test "round robin: each agent in turn, after the last one offered", c do
    q = queue(c, "round_robin")
    {p1, [a]} = caller(q, c.tenant.id)
    send(p1, {:do, :answered, a})
    send(p1, :hang_up)
    {p2, [b]} = caller(q, c.tenant.id)
    {_p3, [c3]} = caller(q, c.tenant.id)
    assert [a, b, c3] == [c.a, c.b, c.c]
    send(p2, {:do, :missed, :no_answer})
    sync()
    # The turn goes on from the last offered: the first agent again.
    {_p4, [next]} = caller(q, c.tenant.id)
    assert next == c.a
  end

  test "ring all: every free agent; the ones not answering free again", c do
    q = queue(c, "ring_all")
    {p1, agents} = caller(q, c.tenant.id)
    assert agents == [c.a, c.b, c.c]
    send(p1, {:do, :answered, c.b})
    sync()
    {_p2, agents} = caller(q, c.tenant.id)
    assert agents == [c.a, c.c]
  end

  test "fewest calls today", c do
    q = queue(c, "fewest_calls")
    {p1, [a]} = caller(q, c.tenant.id)
    send(p1, {:do, :answered, a})
    send(p1, :hang_up)
    sync()
    {_p2, [b]} = caller(q, c.tenant.id)
    assert {a, b} == {c.a, c.b}
  end

  test "not offered: unreachable for a while, on a call, on do not disturb, resting after a call",
       c do
    q = queue(c, "longest_idle", %{wrapup_seconds: 60})
    # 101 has no phone reachable: kept out 30 seconds.
    {p1, [a]} = caller(q, c.tenant.id)
    assert a == c.a
    send(p1, {:do, :missed, :failed})
    sync()
    # 102 on a call it placed; 103 on do not disturb: nobody to offer.
    send(p1, {:do, :in_use, c.b})
    ext = Core.get_extension!(c.scope, c.c)
    {:ok, ext} = Core.update_extension(c.scope, ext, %{dnd: true}, @actor)
    Cache.clear()
    sync()
    p2 = waiting_caller(q, c.tenant.id)
    assert Queues.status(q.id) == %{waiting: 2}

    # 103 back: offered; answered and hung up, it rests (60 seconds) and is not offered again.
    {:ok, _} = Core.update_extension(c.scope, ext, %{dnd: false}, @actor)
    Cache.clear()
    send(Queues, :tick)
    assert_receive {:offer, ^p2, [c3]}, 1_000
    assert c3 == c.c
    send(p2, {:do, :answered, c3})
    send(p2, :hang_up)
    sync()
    _p3 = waiting_caller(q, c.tenant.id)
  end

  test "the company's waits: before the next agent, and before an unreachable one again", c do
    {:ok, _} =
      Core.save_call_settings(
        c.scope,
        %{queue_retry_seconds: 1, queue_away_seconds: 5},
        @actor
      )

    q = queue(c, "longest_idle")
    {p1, [a]} = caller(q, c.tenant.id)
    send(p1, {:do, :missed, :failed})
    # The next agent after a second (3 without the setting).
    assert_receive {:offer, ^p1, [b]}, 2_500
    assert {a, b} == {c.a, c.b}

    out = :sys.get_state(Queues).agents[c.a].away_until - System.system_time(:millisecond)
    assert out in 1..5_000
  end

  test "a paused or logged-out agent is skipped until available again", c do
    q = queue(c, "longest_idle")
    {:ok, _} = Core.set_agent_status(c.scope, c.a, %{status: "paused", reason: "lunch"}, @actor)
    {:ok, _} = Core.set_agent_status(c.scope, c.b, %{status: "logged_out"}, @actor)
    Cache.clear()
    {_p1, [only]} = caller(q, c.tenant.id)
    assert only == c.c
    p2 = waiting_caller(q, c.tenant.id)

    {:ok, _} = Core.set_agent_status(c.scope, c.a, %{status: "available"}, @actor)
    Cache.clear()
    send(Queues, :tick)
    assert_receive {:offer, ^p2, [back]}, 1_000
    assert back == c.a
  end

  test "a caller's position and estimated wait", c do
    q = queue(c, "longest_idle", %{members: [%{extension_id: c.a}], wrapup_seconds: 60})
    {p1, [a]} = caller(q, c.tenant.id)
    assert standing(p1) == {1, nil}
    assert Queues.standing(q.id) == nil
    send(p1, {:do, :answered, a})
    p2 = waiting_caller(q, c.tenant.id)
    p3 = waiting_caller(q, c.tenant.id)
    # No call has ended yet: the position only.
    assert {standing(p1), standing(p2), standing(p3)} == {nil, {1, nil}, {2, nil}}

    # One ended: that long and the rest after it, for each caller up to and including them.
    send(p1, :hang_up)
    sync()
    assert {1, first} = standing(p2)
    assert {2, second} = standing(p3)
    assert first in 60_000..75_000 and second in 120_000..150_000

    # The only agent paused: nothing to estimate by.
    {:ok, _} = Core.set_agent_status(c.scope, c.a, %{status: "paused", reason: "lunch"}, @actor)
    Cache.clear()
    assert standing(p2) == {1, nil}
  end

  test "what is said: the minutes rounded up; no estimate, the position only" do
    said = fn standing ->
      for {_app, arg} <- QPBX.Telephony.Voice.apps([{:standing, standing}], "en"),
          do: arg |> String.split("!") |> List.last() |> String.replace(~r/^en number .* /, "")
    end

    position = ["ivr/ivr-you_are_number.wav", "3", "ivr/ivr-in_line.wav"]
    assert said.({3, nil}) == position
    assert said.({3, 60_000}) == position ++ ["ivr/ivr-less_than.wav", "1", "time/minute.wav"]

    assert said.({3, 60_001}) ==
             position ++ ["ivr/ivr-estimated_hold_time.wav", "2", "time/minutes.wav"]
  end

  describe "a callback's place (#53)" do
    # Joins as the callback of a caller who first joined `ago` seconds ago.
    defp callback(q, tid, turn, ago) do
      test = self()
      since = DateTime.add(DateTime.utc_now(), -ago)

      spawn_link(fn ->
        {:ok, _} = Queues.join(q, tid, %{turn: turn, since: since}) && loop(test, q)
      end)
    end

    test "before who joined later; one agent kept for it, also ring all; its call takes both",
         c do
      q = queue(c, "ring_all")
      {p1, all} = caller(q, c.tenant.id)
      p2 = waiting_caller(q, c.tenant.id)
      cb = callback(q, c.tenant.id, "cb", 60)
      refute_receive {:offer, ^cb, _}, 200
      assert standing(p2) == {3, nil}

      for a <- all, a != c.a, do: send(p2, {:do, :in_use, a})
      # Answered once both are marked: p1 must not free its agents before.
      standing(p2)
      send(p1, :hang_up)
      assert_receive {:offer, ^cb, [agent]}, 1_500
      assert agent == c.a

      assert {[%{ringing: false}], ["cb"], %{^agent => "ringing"}} = Queues.live(q, c.tenant.id)

      # The call back is answered: its process has the place and the agent, its callback's can go.
      assert {:ok, _, [^agent]} = Queues.take(q, c.tenant.id, "cb", %{callback: "cb"})
      send(cb, :hang_up)
      assert {1, _} = Queues.standing(q.id)

      assert {[%{callback: "cb", ringing: true}, _], [], %{^agent => "ringing"}} =
               Queues.live(q, c.tenant.id)

      # The place is gone (the queues' process restarted): it joins.
      assert {:ok, _, nil} = Queues.take(q, c.tenant.id, "other", %{})
    end

    test "a caller choosing is not offered; their agents are free for the next one", c do
      q = queue(c, "longest_idle", %{members: [%{extension_id: c.a}]})
      {p1, [a]} = caller(q, c.tenant.id)
      p2 = waiting_caller(q, c.tenant.id)
      send(p1, {:do, :choosing, true})
      assert_receive {:offer, ^p2, [^a]}, 1_000
      send(p1, {:do, :choosing, false})
      send(p2, :hang_up)
      assert_receive {:offer, ^p1, [^a]}, 1_500
    end
  end
end
