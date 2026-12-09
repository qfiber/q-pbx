defmodule QPBX.Telephony.QueueReports do
  @moduledoc """
  Reports on a tenant's call queues over a range of days: per queue (calls, answered in time,
  abandoned, waits), by day and by hour of the day, and per agent (calls taken, talk and rest
  time, missed, pauses). From `queue_calls`; an agent's talk time is its leg's in the call
  records (`cdrs`), so the two agree, also after the agent transfers the caller; a call still in
  progress has none yet. A call belongs to the day it joined the queue, in the tenant's time zone.
  """
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Core.{LocalDay, Scope}
  alias QPBX.Repo
  alias QPBX.Telephony.{Cdr, QueueCall}

  @days 7
  @max_days 366
  @counts ~w(calls answered in_time abandoned overflow answer_wait abandon_wait)a

  @doc """
  `filters`: `from` and `to` (days, inclusive; the last #{@days} by default, #{@max_days} at
  most) and `queue_id`. `{:error, message}` for a filter that makes no sense.
  """
  @spec report(Scope.t(), map) :: {:ok, map} | {:error, String.t()}
  def report(%Scope{kind: :tenant} = scope, filters) do
    tz = Core.my_tenant(scope).timezone
    queues = Core.list_queues(scope)

    with {:ok, from, to} <- days(filters, tz),
         {:ok, queue} <- queue(filters["queue_id"], queues) do
      range = {LocalDay.start(from, tz), LocalDay.start(Date.add(to, 1), tz)}
      calls = calls(scope.tenant_id, range, queue)

      {rows, times, taken, missed} =
        Scope.run(scope, fn ->
          {Repo.all(per_queue(calls, queues)), Repo.all(per_hour(calls, tz)),
           Repo.all(per_agent(calls)), Repo.all(missed(calls))}
        end)

      {:ok,
       %{
         from: from,
         to: to,
         total: rows |> sum() |> averages(),
         queues: queue_rows(rows, if(queue, do: [queue], else: queues)),
         days: by(times, :day, Date.range(from, to)),
         hours: by(times, :hour, 0..23),
         agents: agents(scope, queue, taken, missed, Core.agent_pauses(scope, range))
       }}
    end
  end

  ## Filters

  defp days(f, tz) do
    with {:ok, to} <- day(f["to"], today(tz)),
         {:ok, from} <- day(f["from"], Date.add(to, 1 - @days)) do
      cond do
        Date.after?(from, to) -> {:error, "from is after to"}
        Date.diff(to, from) >= @max_days -> {:error, "at most #{@max_days} days"}
        true -> {:ok, from, to}
      end
    end
  end

  defp day(empty, default) when empty in [nil, ""], do: {:ok, default}

  defp day(text, _default) do
    with {:error, _} <- Date.from_iso8601(text), do: {:error, "dates are YYYY-MM-DD"}
  end

  defp today(tz) do
    case DateTime.now(tz) do
      {:ok, now} -> DateTime.to_date(now)
      _ -> Date.utc_today()
    end
  end

  defp queue(empty, _queues) when empty in [nil, ""], do: {:ok, nil}

  defp queue(id, queues) do
    case Enum.find(queues, &(&1.id == id)) do
      nil -> {:error, "no such queue"}
      queue -> {:ok, queue}
    end
  end

  ## Queries

  defp calls(tid, {from, to}, queue) do
    calls =
      from c in QueueCall,
        where: c.tenant_id == ^tid and c.joined_at >= ^from and c.joined_at < ^to

    if queue, do: where(calls, [c], c.queue_id == ^queue.id), else: calls
  end

  defmacrop waited(c),
    do:
      quote(
        do: fragment("extract(epoch from ? - ?)::float", unquote(c).left_at, unquote(c).joined_at)
      )

  defp per_queue(calls, queues) do
    # Each call against its queue's target, as it is set now.
    in_time =
      Enum.reduce(queues, dynamic(false), fn q, any ->
        dynamic([c], ^any or (c.queue_id == ^q.id and waited(c) <= ^q.target_seconds))
      end)

    from c in calls,
      group_by: c.queue_id,
      select: %{
        queue_id: c.queue_id,
        calls: count(),
        answered: filter(count(), c.outcome == "answered"),
        abandoned: filter(count(), c.outcome == "abandoned"),
        overflow: filter(count(), c.outcome == "overflow"),
        answer_wait: coalesce(filter(sum(waited(c)), c.outcome == "answered"), 0.0),
        abandon_wait: coalesce(filter(sum(waited(c)), c.outcome == "abandoned"), 0.0),
        longest_wait: max(waited(c))
      },
      select_merge:
        ^%{in_time: dynamic([c], filter(count(), c.outcome == "answered" and ^in_time))}
  end

  defp per_hour(calls, tz) do
    local =
      from c in calls,
        select: %{
          outcome: c.outcome,
          at: fragment("? at time zone 'UTC' at time zone ?", c.joined_at, ^tz)
        }

    from l in subquery(local),
      group_by: [fragment("?::date", l.at), fragment("extract(hour from ?)", l.at), l.outcome],
      select: %{
        day: fragment("?::date", l.at),
        hour: fragment("extract(hour from ?)::int", l.at),
        outcome: l.outcome,
        calls: count()
      }
  end

  defp per_agent(calls) do
    # The agent's own leg: answered when the wait ended (the call records hold whole seconds).
    leg =
      from r in Cdr,
        where:
          r.call_uuid == parent_as(:call).call_uuid and r.tenant_id == parent_as(:call).tenant_id and
            r.leg == "b" and r.disposition == "answered" and
            fragment(
              "abs(extract(epoch from ? - ?)) < 10",
              r.answered_at,
              parent_as(:call).left_at
            ),
        order_by:
          fragment("abs(extract(epoch from ? - ?))", r.answered_at, parent_as(:call).left_at),
        limit: 1,
        select: %{billsec: r.billsec}

    from c in calls,
      as: :call,
      left_lateral_join: l in subquery(leg),
      on: true,
      where: c.outcome == "answered" and not is_nil(c.agent_extension_id),
      group_by: c.agent_extension_id,
      select:
        {c.agent_extension_id,
         %{
           taken: count(),
           talk_seconds: coalesce(sum(l.billsec), 0),
           wrapup_seconds: coalesce(sum(c.wrapup_seconds), 0)
         }}
  end

  defp missed(calls) do
    each = from c in calls, select: %{extension_id: fragment("unnest(?)", c.missed)}

    from m in subquery(each),
      group_by: m.extension_id,
      select: {type(m.extension_id, Ecto.UUID), count()}
  end

  ## Results

  # Every queue, also one without calls; then removed ones that had some (no name).
  defp queue_rows(rows, queues) do
    by_id = Map.new(rows, &{&1.queue_id, &1})

    known =
      for q <- queues do
        row = by_id[q.id] || sum([])

        row
        |> averages()
        |> Map.merge(%{id: q.id, name: q.name, target_seconds: q.target_seconds})
      end

    ids = MapSet.new(queues, & &1.id)

    removed =
      for r <- rows, r.queue_id not in ids do
        # Its target is gone with it.
        r
        |> averages()
        |> Map.merge(%{id: r.queue_id, name: nil, target_seconds: nil, in_time: nil})
      end

    known ++ removed
  end

  defp sum(rows) do
    @counts
    |> Map.new(fn key -> {key, rows |> Enum.map(& &1[key]) |> Enum.sum()} end)
    |> Map.put(:longest_wait, rows |> Enum.map(& &1.longest_wait) |> Enum.max(fn -> 0 end))
  end

  defp averages(row) do
    row
    |> Map.take(~w(calls answered in_time abandoned overflow)a)
    |> Map.merge(%{
      average_answer_seconds: average(row.answer_wait, row.answered),
      average_abandon_seconds: average(row.abandon_wait, row.abandoned),
      longest_wait_seconds: round(row.longest_wait)
    })
  end

  defp average(_total, 0), do: nil
  defp average(total, n), do: round(total / n)

  # A row for every day or hour, also one without calls.
  defp by(times, key, all) do
    counts =
      Enum.reduce(times, %{}, fn t, acc ->
        Map.update(acc, {t[key], t.outcome}, t.calls, &(&1 + t.calls))
      end)

    for k <- all do
      ~w(answered abandoned overflow)a
      |> Map.new(&{&1, Map.get(counts, {k, to_string(&1)}, 0)})
      |> Map.put(key, k)
    end
  end

  # The agents now, and whoever else took or missed a call or paused in those days (no number when
  # the extension is gone). With one queue: its agents and who took or missed its calls.
  defp agents(scope, queue, taken, missed, pauses) do
    taken = Map.new(taken)
    missed = Map.new(missed)
    pauses = Enum.group_by(pauses, & &1.extension_id, &Map.delete(&1, :extension_id))
    active = Map.keys(taken) ++ Map.keys(missed)

    members =
      if queue,
        do: Enum.map(queue.members, & &1.extension_id),
        else: Enum.map(Core.list_agents(scope), & &1.id) ++ Map.keys(pauses)

    ids = Enum.uniq(members ++ active)
    names = Core.extension_names(scope, ids)

    ids
    |> Enum.map(fn id ->
      {number, name} = names[id] || {nil, nil}
      pauses = pauses[id] || []

      %{taken: 0, talk_seconds: 0, wrapup_seconds: 0}
      |> Map.merge(taken[id] || %{})
      |> Map.merge(%{
        id: id,
        number: number,
        name: name,
        missed: missed[id] || 0,
        paused_seconds: pauses |> Enum.map(& &1.seconds) |> Enum.sum(),
        pauses: pauses
      })
    end)
    |> Enum.sort_by(&{is_nil(&1.number), &1.number})
  end
end
