defmodule QPBX.Telephony.CallReports do
  @moduledoc """
  Reports on a tenant's calls with the outside over a range of days (#21): totals, by day, by hour
  of the day, per number, extension and ring group. Calls between extensions are left out. From
  the call records (`cdrs`) and, for ring groups, the calls' paths (`call_paths`).

  A call counts as answered when the other side's phone answered, or it reached a conference room
  or fax box. A menu, a queue's music or a voicemail box also picks up the line, but nobody did:
  missed. Talk time is what those phones talked, not the time in a menu. A call
  belongs to the day it started, in the tenant's time zone.
  """
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Core.{Numbers, Scope}
  alias QPBX.Repo
  alias QPBX.Telephony.{Cache, CallPath, Cdr, ReportRange}

  @outcomes ~w(answered missed outgoing)a
  # The phone stopped ringing because another one took the call: not missed.
  @taken ~w(LOSE_RACE PICKED_OFF)

  @doc """
  `filters`: `from` and `to` as `ReportRange.parse/2`; `number` (one of the company's, E.164: the
  calls that came in on it) and `extension` (a number: the calls it placed, and those that rang it).
  """
  @spec report(Scope.t(), map) :: {:ok, map} | {:error, String.t()}
  def report(%Scope{kind: :tenant} = scope, filters) do
    tz = Core.my_tenant(scope).timezone

    with {:ok, range} <- ReportRange.parse(filters, tz) do
      # Read outside the transaction: what the cache loads must not be under its restrictions.
      names = %{
        rule: Core.number_rule(scope),
        tenant: Cache.tenant(scope.tenant_id),
        ring_groups: Map.new(Core.list_ring_groups(scope), &{&1.id, &1.name})
      }

      {:ok, report} =
        Scope.run(scope, fn ->
          {:ok, build(calls(scope.tenant_id, range, tz), range, names, filters)}
        end)

      {:ok, %{report | extensions: named(report.extensions, names.tenant)}}
    end
  end

  defp build(all, range, names, filters) do
    as_sent = as_sent(all, names.rule)

    calls =
      all
      |> on_number(filters["number"], as_sent, names.rule)
      |> of_extension(filters["extension"])

    times = Repo.all(per_hour(calls))

    %{
      from: range.from,
      to: range.to,
      total: total(times),
      days: ReportRange.by(times, :day, range, @outcomes),
      hours: ReportRange.by(times, :hour, range, @outcomes),
      numbers: numbers(Repo.all(per_number(calls)), as_sent),
      extensions: extensions(Repo.all(placed(calls)), Repo.all(rung(calls))),
      ring_groups: ring_groups(names.ring_groups, calls)
    }
  end

  ## The calls

  # One row a call: `incoming` (a carrier brought it, also when it was then forwarded out, which
  # its record calls outbound), the tenant's local time, whether it was answered and its talk time.
  defp calls(tid, range, tz) do
    talked =
      from r in Cdr,
        where:
          r.call_uuid == parent_as(:call).call_uuid and r.tenant_id == parent_as(:call).tenant_id and
            r.leg == "b" and r.disposition == "answered",
        # `int`: a sum of a sum would come back as a decimal.
        select: %{seconds: fragment("sum(?)::int", r.billsec)}

    each =
      from c in outside(tid, range),
        left_lateral_join: t in subquery(talked),
        on: true,
        left_join: p in CallPath,
        on: p.call_uuid == c.call_uuid and p.tenant_id == c.tenant_id,
        select: %{
          call_uuid: c.call_uuid,
          tenant_id: c.tenant_id,
          incoming: not is_nil(c.trunk_id),
          caller: c.caller_number,
          destination: c.destination,
          at: fragment("? at time zone 'UTC' at time zone ?", c.started_at, ^tz),
          answered:
            fragment(
              """
              ? is not null or exists (
                select 1 from unnest(?) s
                where s->>'type' in ('conference', 'fax') or s->>'result' = 'picked_up')
              """,
              t.seconds,
              p.steps
            ),
          talk: coalesce(t.seconds, c.billsec)
        }

    from(c in subquery(each), as: :call)
  end

  defp outside(tid, range) do
    from c in Cdr,
      as: :call,
      where: c.tenant_id == ^tid and c.leg == "a",
      where: c.started_at >= ^range.start and c.started_at < ^range.stop,
      where: not is_nil(c.trunk_id) or c.direction == "outbound"
  end

  # How carriers wrote the tenant's numbers (with or without the +, or the country): as sent =>
  # E.164.
  defp as_sent(calls, rule) do
    sent = from c in calls, where: c.incoming, distinct: true, select: c.destination

    for n <- Repo.all(sent), is_binary(n), into: %{}, do: {n, e164(n, rule)}
  end

  defp e164(n, rule) do
    case Numbers.to_e164(n, rule) do
      {:ok, e164} -> e164
      :error -> "+" <> String.trim_leading(n, "+")
    end
  end

  defp on_number(calls, number, as_sent, rule) when is_binary(number) and number != "" do
    number = e164(number, rule)
    sent = for {sent, ^number} <- as_sent, do: sent
    where(calls, [c], c.incoming and c.destination in ^sent)
  end

  defp on_number(calls, _none, _as_sent, _rule), do: calls

  defp of_extension(calls, number) when is_binary(number) and number != "" do
    rang =
      from r in Cdr,
        where:
          r.call_uuid == parent_as(:call).call_uuid and r.tenant_id == parent_as(:call).tenant_id and
            r.leg == "b" and is_nil(r.trunk_id) and r.destination == ^number

    where(calls, [c], (not c.incoming and c.caller == ^number) or (c.incoming and exists(rang)))
  end

  defp of_extension(calls, _none), do: calls

  ## Queries

  defp per_hour(calls) do
    rows =
      from c in calls,
        select: %{
          at: c.at,
          answered: c.answered,
          talk: c.talk,
          outcome:
            fragment(
              "case when not ? then 'outgoing' when ? then 'answered' else 'missed' end",
              c.incoming,
              c.answered
            )
        }

    from r in subquery(rows),
      group_by: [fragment("?::date", r.at), fragment("extract(hour from ?)", r.at), r.outcome],
      select: %{
        day: fragment("?::date", r.at),
        hour: fragment("extract(hour from ?)::int", r.at),
        outcome: r.outcome,
        calls: count(),
        answered: filter(count(), r.answered),
        talk: coalesce(filter(sum(r.talk), r.answered), 0)
      }
  end

  defp per_number(calls) do
    from c in calls,
      where: c.incoming,
      group_by: c.destination,
      select: %{
        sent: c.destination,
        calls: count(),
        answered: filter(count(), c.answered),
        talk_seconds: coalesce(filter(sum(c.talk), c.answered), 0)
      }
  end

  defp placed(calls) do
    from c in calls,
      where: not c.incoming,
      group_by: c.caller,
      select:
        {c.caller, %{placed: count(), placed_talk: coalesce(filter(sum(c.talk), c.answered), 0)}}
  end

  # Once per call, however often or on however many phones it rang there.
  defp rung(calls) do
    each =
      from c in calls,
        join: r in Cdr,
        on: r.call_uuid == c.call_uuid and r.tenant_id == c.tenant_id,
        where: c.incoming and r.leg == "b" and is_nil(r.trunk_id),
        group_by: [c.call_uuid, r.destination],
        select: %{
          number: r.destination,
          answered: fragment("bool_or(? = 'answered')", r.disposition),
          taken: fragment("bool_or(coalesce(?, '') = any(?))", r.hangup_cause, ^@taken),
          talk: fragment("(sum(?) filter (where ? = 'answered'))::int", r.billsec, r.disposition)
        }

    from e in subquery(each),
      group_by: e.number,
      select:
        {e.number,
         %{
           answered: filter(count(), e.answered),
           missed: filter(count(), not e.answered and not e.taken),
           answered_talk: coalesce(sum(e.talk), 0)
         }}
  end

  ## Results

  defp total(times) do
    sum = fn outcomes, key ->
      times |> Enum.filter(&(&1.outcome in outcomes)) |> Enum.map(& &1[key]) |> Enum.sum()
    end

    talk = sum.(~w(answered outgoing), :talk)
    talked = sum.(~w(answered outgoing), :answered)

    %{
      incoming: sum.(~w(answered missed), :calls),
      answered: sum.(~w(answered), :calls),
      missed: sum.(~w(missed), :calls),
      outgoing: sum.(~w(outgoing), :calls),
      outgoing_answered: sum.(~w(outgoing), :answered),
      talk_seconds: talk,
      average_talk_seconds: if(talked > 0, do: round(talk / talked))
    }
  end

  defp numbers(rows, as_sent) do
    rows
    |> Enum.group_by(&as_sent[&1.sent])
    |> Enum.map(fn {number, rows} ->
      [calls, answered, talk] =
        for key <- ~w(calls answered talk_seconds)a, do: rows |> Enum.map(& &1[key]) |> Enum.sum()

      %{
        number: number,
        calls: calls,
        answered: answered,
        missed: calls - answered,
        talk_seconds: talk
      }
    end)
    |> busiest(& &1.calls, & &1.number)
  end

  # Those with calls in the range.
  defp extensions(placed, rung) do
    none = %{placed: 0, placed_talk: 0, answered: 0, missed: 0, answered_talk: 0}

    (placed ++ rung)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {number, figures} ->
      f = Enum.reduce(figures, none, &Map.merge(&2, &1))

      %{
        number: number,
        placed: f.placed,
        answered: f.answered,
        missed: f.missed,
        talk_seconds: f.placed_talk + f.answered_talk
      }
    end)
    |> busiest(&(&1.placed + &1.answered + &1.missed), & &1.number)
  end

  # No name when the extension is gone.
  defp named(extensions, tenant) do
    for e <- extensions do
      ext = tenant && Cache.extension(tenant, :number, e.number)
      Map.put(e, :name, ext && ext.name)
    end
  end

  defp ring_groups(names, calls) do
    from(c in calls,
      join: p in CallPath,
      on: p.call_uuid == c.call_uuid and p.tenant_id == c.tenant_id,
      where:
        c.incoming and
          fragment("exists (select 1 from unnest(?) s where s->>'type' = 'ring_group')", p.steps),
      select: p.steps
    )
    |> Repo.stream()
    |> Enum.reduce(%{}, fn steps, acc ->
      steps |> group_outcomes() |> Enum.reduce(acc, &tally/2)
    end)
    |> Enum.map(fn {id, g} ->
      g
      |> Map.merge(%{id: id, name: names[id] || g.name})
      |> Map.put(:missed, g.calls - g.answered)
    end)
    |> busiest(& &1.calls, & &1.name)
  end

  # `%{id => {name, answered?}}`: a group rings its members one after another or at once, so the
  # phones rung right after it in the path are its own.
  defp group_outcomes([%{"type" => "ring_group", "id" => id, "name" => name} | rest]) do
    answered =
      rest
      |> Enum.take_while(&(&1["type"] == "ring"))
      |> Enum.any?(&(&1["result"] in ["answered", "picked_up"]))

    rest
    |> group_outcomes()
    |> Map.update(id, {name, answered}, fn {_, later} -> {name, answered or later} end)
  end

  defp group_outcomes([_ | rest]), do: group_outcomes(rest)
  defp group_outcomes([]), do: %{}

  defp tally({id, {name, answered}}, acc) do
    g = acc[id] || %{name: name, calls: 0, answered: 0}

    Map.put(acc, id, %{
      g
      | calls: g.calls + 1,
        answered: g.answered + if(answered, do: 1, else: 0)
    })
  end

  defp busiest(rows, calls, name), do: Enum.sort_by(rows, &{-calls.(&1), name.(&1)})
end
