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
      {:do, :in_use, ext} -> Calls.mark_in_use(ext)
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
end
