defmodule QPBX.Telephony.Queues do
  @moduledoc """
  The call queues' state (`QPBX.Core.Queue`), one process where call control runs (the cell's
  leader), for every tenant: the callers waiting in each queue, in the order they joined, and
  each agent's state. One place for both, so an agent in two queues is never offered two calls
  at once, whichever media server the callers are on.

  A caller's call process joins (`join/3`) and waits hearing the hold music
  (`QPBX.Telephony.QueueFlow`). The queue offers the first callers to free agents by its
  strategy (`{:queue_offer, ext_ids}` to the call process, which rings them) and learns the
  result (`answered/2`, `missed/2`). An agent is free when available (not logged out or paused:
  `QPBX.Core.Agents`, from the snapshot), not offered, not on a call (an
  answered call it took or placed: `QPBX.Telephony.Calls.in_use/0`), not on do not disturb, not
  resting after a queue call (`wrapup_seconds`) and not away: an offer whose dial failed (no
  phone registered) keeps the agent out for 30 seconds (`queue_away_seconds`). An offer not
  answered sends the agent to the back (longest idle) and lets the caller wait 3 seconds
  (`queue_retry_seconds`) before the next; both are the company's call settings.

  A call process that ends leaves its queue (monitored); one whose agent answered frees the agent
  into wrap-up. This process restarting loses its state: the waiting call processes join again
  (they monitor it). `fewest_calls` counts the answered calls of the current UTC day, here
  (shortcut: lost on a restart and not shared across a cell's leaders over time; count from
  `queue_calls` if reports show the difference).

  A caller who asked to be called back (#53) keeps the place they had: the callback's process
  (`Callbacks.Turn`, `info.turn`) waits here for them, the order being by when each caller first
  joined (`info.since`). It is offered one agent, also when the queue rings all; the call it
  places takes over its place and agent (`take/4`).

  `standing/1` is a caller's position and estimated wait: the callers up to and including them,
  times the queue's average call (a moving average, and the rest after it), shared by the agents
  working now. No estimate without an agent working or before the queue's first call has ended
  (shortcut: kept here, so also after a restart; seed it from `queue_calls` if that matters).
  """
  use GenServer
  require Logger
  alias QPBX.Telephony.{Cache, Calls}

  @tick 1_000
  # How much the last call counts in the queue's average call.
  @newest 0.2

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  The calling process waits in `queue` (a `QPBX.Core.Queue` of `tenant_id`); `{:ok, pid}` of
  this process, to monitor.
  """
  def join(queue, tenant_id, info),
    do: GenServer.call(__MODULE__, {:join, queue, tenant_id, self(), info})

  @doc """
  The calling process, the call a callback placed, takes over the place of `turn` and the agents
  kept for it: `{:ok, pid, agents | nil}`; no such place (this process restarted): it joins.
  """
  def take(queue, tenant_id, turn, info),
    do: GenServer.call(__MODULE__, {:take, queue, tenant_id, turn, self(), info})

  @doc "The calling process's caller is choosing something: nothing is offered, until `false`."
  def choosing(queue_id, on?),
    do: GenServer.cast(__MODULE__, {:choosing, queue_id, self(), on?})

  @doc "The calling process's offer was answered by `ext_id`."
  def answered(queue_id, ext_id),
    do: GenServer.cast(__MODULE__, {:answered, queue_id, self(), ext_id})

  @doc "The calling process's offer was not answered: `:no_answer`, or `:failed` (unreachable)."
  def missed(queue_id, why), do: GenServer.cast(__MODULE__, {:missed, queue_id, self(), why})

  @doc "The calling process leaves its queue (it goes elsewhere)."
  def leave(queue_id), do: GenServer.cast(__MODULE__, {:leave, queue_id, self()})

  @doc """
  The calling process's place in its queue: `{position, estimated_wait_ms}` (nil: no estimate), or
  nil when it is not waiting there (or this process is restarting).
  """
  def standing(queue_id) do
    GenServer.call(__MODULE__, {:standing, queue_id})
  catch
    :exit, _ -> nil
  end

  @doc "The callers waiting in a queue (`%{waiting: n}`), for tests."
  def status(queue_id), do: GenServer.call(__MODULE__, {:status, queue_id})

  @doc """
  A queue now, for the wallboard: the callers waiting, in their order (`%{call_id, caller, since,
  ringing, callback}`: an agent's phone rings for it; the callback it came from), the callbacks
  being called now, and its agents' states by extension id, by the rule that also decides the offers.
  """
  def live(queue, tenant_id) do
    {callers, calling, agents} = GenServer.call(__MODULE__, {:live, queue})
    seen = {Cache.tenant(tenant_id), Calls.in_use(), now()}
    {callers, calling, Map.new(agents, fn {id, a} -> {id, agent_state(a, id, seen)} end)}
  end

  @doc "The states `live/2` gives an agent."
  def agent_states,
    do: ~w(available ringing on_call wrapup paused logged_out dnd unreachable)

  @impl true
  def init(_) do
    :timer.send_interval(@tick, :tick)
    {:ok, %{queues: %{}, agents: %{}, turns: %{}, average: %{}, day: Date.utc_today()}}
  end

  @impl true
  def handle_call({:join, queue, tid, pid, info}, _from, s) do
    ref = Process.monitor(pid)
    now = now()

    caller = %{
      pid: pid,
      ref: ref,
      info: info,
      since: info[:since] || DateTime.utc_now(),
      choosing: false,
      eligible: now,
      offer: nil,
      agent: nil,
      answered: nil
    }

    s =
      update_in(s, [:queues, Access.key(queue.id, %{waiting: []})], fn qs ->
        waiting = Enum.sort_by(qs.waiting ++ [caller], & &1.since, DateTime)
        Map.merge(qs, %{queue: queue, tenant_id: tid, waiting: waiting})
      end)

    {:reply, {:ok, self()}, dispatch(s)}
  end

  def handle_call({:take, queue, tid, turn, pid, info}, from, s) do
    case Enum.find(get_in(s, [:queues, queue.id, :waiting]) || [], &(&1.info[:turn] == turn)) do
      nil ->
        {:reply, {:ok, engine}, s} = handle_call({:join, queue, tid, pid, info}, from, s)
        {:reply, {:ok, engine, nil}, s}

      c ->
        Process.demonitor(c.ref, [:flush])
        ref = Process.monitor(pid)
        s = update_caller(s, queue.id, c.pid, &%{&1 | pid: pid, ref: ref, info: info})
        {:reply, {:ok, self(), c.offer}, s}
    end
  end

  def handle_call({:standing, qid}, {pid, _}, s) do
    waiting = for c <- get_in(s, [:queues, qid, :waiting]) || [], is_nil(c.agent), do: c.pid

    case Enum.find_index(waiting, &(&1 == pid)) do
      nil -> {:reply, nil, s}
      i -> {:reply, {i + 1, estimate(s, s.queues[qid], i + 1)}, s}
    end
  end

  def handle_call({:status, qid}, _from, s) do
    waiting = for c <- get_in(s, [:queues, qid, :waiting]) || [], is_nil(c.agent), do: c
    {:reply, %{waiting: length(waiting)}, s}
  end

  def handle_call({:live, queue}, _from, s) do
    {turns, callers} =
      (get_in(s, [:queues, queue.id, :waiting]) || [])
      |> Enum.filter(&is_nil(&1.agent))
      |> Enum.split_with(& &1.info[:turn])

    callers =
      for c <- callers do
        %{
          call_id: c.info[:call_id],
          caller: c.info[:caller],
          since: c.info[:since],
          ringing: c.offer != nil,
          callback: c.info[:callback]
        }
      end

    calling = for %{offer: [_ | _]} = c <- turns, do: c.info.turn
    agents = for m <- queue.members, do: {m.extension_id, agent(s, m.extension_id)}
    {:reply, {callers, calling, agents}, s}
  end

  @impl true
  def handle_cast({:answered, qid, pid, ext_id}, s) do
    s =
      with_caller(s, qid, pid, fn s, c ->
        # The other agents rung with it (ring all) are free again.
        s = free(s, List.delete(c.offer || [], ext_id), :keep)
        s = put_agent(s, ext_id, busy: {:call, pid})
        s = update_in(s, [:agents, ext_id, :calls], &Map.update(&1, qid, 1, fn n -> n + 1 end))
        {s, %{c | offer: nil, agent: ext_id, answered: now()}}
      end)

    {:noreply, s}
  end

  def handle_cast({:missed, qid, pid, why}, s) do
    s =
      with_caller(s, qid, pid, fn s, c ->
        settings = Cache.settings(s.queues[qid].tenant_id)
        why = if why == :failed, do: {:failed, settings.queue_away_seconds * 1_000}, else: why
        s = free(s, c.offer || [], why)
        {s, %{c | offer: nil, eligible: now() + settings.queue_retry_seconds * 1_000}}
      end)

    {:noreply, dispatch(s)}
  end

  def handle_cast({:choosing, qid, pid, on?}, s) do
    s =
      with_caller(s, qid, pid, fn s, c ->
        {free(s, c.offer || [], :keep), %{c | offer: nil, choosing: on?}}
      end)

    {:noreply, dispatch(s)}
  end

  def handle_cast({:leave, qid, pid}, s), do: {:noreply, s |> drop(qid, pid) |> dispatch()}

  @impl true
  def handle_info(:tick, s) do
    today = Date.utc_today()
    s = if today != s.day, do: reset_counts(%{s | day: today}), else: s
    {:noreply, dispatch(s)}
  end

  # A caller's call process ended: out of its queue; its agent rests.
  def handle_info({:DOWN, _ref, :process, pid, _}, s) do
    qids = for {qid, qs} <- s.queues, Enum.any?(qs.waiting, &(&1.pid == pid)), do: qid
    {:noreply, qids |> Enum.reduce(s, &drop(&2, &1, pid)) |> dispatch()}
  end

  def handle_info(_msg, s), do: {:noreply, s}

  defp drop(s, qid, pid) do
    case get_in(s, [:queues, qid]) do
      nil ->
        s

      qs ->
        {gone, rest} = Enum.split_with(qs.waiting, &(&1.pid == pid))
        Enum.each(gone, &Process.demonitor(&1.ref, [:flush]))

        s = Enum.reduce(gone, s, &release(&2, &1, qs.queue))

        if rest == [],
          do: %{s | queues: Map.delete(s.queues, qid)},
          else: put_in(s, [:queues, qid, :waiting], rest)
    end
  end

  # A caller gone: the agents it was offered are free; the one it talked to rests.
  defp release(s, %{agent: nil} = c, _queue), do: free(s, c.offer || [], :keep)

  defp release(s, c, queue) do
    now = now()
    took = now - c.answered
    average = &(&1 + @newest * (took - &1))

    %{s | average: Map.update(s.average, queue.id, took, average)}
    |> put_agent(c.agent,
      busy: nil,
      idle_since: now,
      rest_until: now + queue.wrapup_seconds * 1_000
    )
  end

  # The estimated wait of the caller at `position`, in milliseconds (nil: nothing to go by).
  defp estimate(s, %{queue: q, tenant_id: tid}, position) do
    seen = {t, _, _} = {Cache.tenant(tid), Calls.in_use(), now()}

    # Out (paused, logged out) also while a call they took before goes on.
    working =
      Enum.count(q.members, fn %{extension_id: id} ->
        agent_state(agent(s, id), id, seen) in ~w(available ringing on_call wrapup) and
          is_nil(t && t.agents_out[id])
      end)

    average = s.average[q.id]

    if average && working > 0,
      do: round(position * (average + q.wrapup_seconds * 1_000) / working)
  end

  # Offers the waiting callers, first come first served, to free agents.
  defp dispatch(s), do: Enum.reduce(Map.keys(s.queues), s, &dispatch_queue/2)

  defp dispatch_queue(qid, s) do
    qs = s.queues[qid]
    now = now()

    qs.waiting
    |> Enum.filter(
      &(is_nil(&1.offer) and is_nil(&1.agent) and not &1.choosing and &1.eligible <= now)
    )
    |> Enum.reduce_while(s, fn caller, s ->
      turn = Map.get(s.turns, qid, -1)

      case pick(s, strategy(qs, caller), free_agents(s, qs), turn) do
        {[], _turn} ->
          {:halt, s}

        {agents, turn} ->
          send(caller.pid, {:queue_offer, agents})
          s = Enum.reduce(agents, s, &put_agent(&2, &1, busy: {:offer, caller.pid}))
          # Kept when the queue empties: the next caller starts after the last agent offered.
          s = %{s | turns: Map.put(s.turns, qid, turn)}
          {:cont, update_caller(s, qid, caller.pid, &%{&1 | offer: agents})}
      end
    end)
  end

  # The queue's agents free now, in the queue's order.
  defp free_agents(s, %{queue: q, tenant_id: tid}) do
    seen = {Cache.tenant(tid), Calls.in_use(), now()}

    for %{extension_id: id} <- q.members,
        agent_state(agent(s, id), id, seen) == "available",
        do: id
  end

  # One rule for who is offered a call and for what the wallboard shows. On a call first: a
  # paused agent may still be talking.
  defp agent_state(%{busy: {:offer, _}}, _id, _seen), do: "ringing"
  defp agent_state(%{busy: {:call, _}}, _id, _seen), do: "on_call"

  defp agent_state(a, id, {t, in_use, now}) do
    cond do
      MapSet.member?(in_use, id) -> "on_call"
      out = t && t.agents_out[id] -> out
      not match?(%{dnd: false}, t && Cache.extension(t, :id, id)) -> "dnd"
      a.rest_until > now -> "wrapup"
      a.away_until > now -> "unreachable"
      true -> "available"
    end
  end

  # A callback keeps one agent while its caller is called, not all of them.
  defp strategy(%{queue: %{strategy: "ring_all"} = q} = qs, %{info: %{turn: _}}),
    do: %{qs | queue: %{q | strategy: "longest_idle"}}

  defp strategy(qs, _caller), do: qs

  defp pick(_s, _qs, [], turn), do: {[], turn}

  defp pick(_s, %{queue: %{strategy: "ring_all"}}, free, turn), do: {free, turn}

  # The first free agent after the last one offered, in the queue's order.
  defp pick(_s, %{queue: %{strategy: "round_robin"} = q}, free, turn) do
    ids = Enum.map(q.members, & &1.extension_id)
    n = length(ids)

    case Enum.find(1..n, &(Enum.at(ids, rem(turn + &1, n)) in free)) do
      nil -> {[], turn}
      step -> {[Enum.at(ids, rem(turn + step, n))], rem(turn + step, n)}
    end
  end

  defp pick(s, %{queue: %{strategy: "fewest_calls", id: qid}}, free, turn),
    do: {[Enum.min_by(free, &{calls(s, &1, qid), agent(s, &1).idle_since})], turn}

  # longest_idle: Enum.min_by keeps the first of equals, the queue's order.
  defp pick(s, _qs, free, turn), do: {[Enum.min_by(free, &agent(s, &1).idle_since)], turn}

  # `why`: :no_answer sends them to the back, {:failed, ms} keeps them out a while, :keep changes
  # nothing but the offer.
  defp free(s, ext_ids, why) do
    Enum.reduce(ext_ids, s, fn id, s ->
      case why do
        :no_answer -> put_agent(s, id, busy: nil, idle_since: now())
        {:failed, ms} -> put_agent(s, id, busy: nil, away_until: now() + ms)
        :keep -> put_agent(s, id, busy: nil)
      end
    end)
  end

  defp with_caller(s, qid, pid, fun) do
    case Enum.find(get_in(s, [:queues, qid, :waiting]) || [], &(&1.pid == pid)) do
      nil ->
        s

      c ->
        {s, c} = fun.(s, c)
        update_caller(s, qid, pid, fn _ -> c end)
    end
  end

  defp update_caller(s, qid, pid, fun),
    do:
      update_in(s, [:queues, qid, :waiting], fn w ->
        Enum.map(w, &if(&1.pid == pid, do: fun.(&1), else: &1))
      end)

  defp agent(s, id),
    do:
      Map.get(s.agents, id, %{busy: nil, rest_until: 0, away_until: 0, idle_since: 0, calls: %{}})

  defp put_agent(s, id, changes),
    do: %{s | agents: Map.put(s.agents, id, Map.merge(agent(s, id), Map.new(changes)))}

  defp calls(s, id, qid), do: Map.get(agent(s, id).calls, qid, 0)

  defp reset_counts(s),
    do: %{s | agents: Map.new(s.agents, fn {id, a} -> {id, %{a | calls: %{}}} end)}

  # Wall-clock milliseconds: an agent never seen has 0 for its times (free, idle longest), which
  # needs a clock that starts above 0 (the BEAM's monotonic one is negative).
  defp now, do: System.system_time(:millisecond)
end
