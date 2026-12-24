defmodule QPBX.Telephony.RingGroups do
  @moduledoc """
  Rings a ring group (`QPBX.Core.RingGroup`), as the call process's next action:

    * `all`: every member at once for `ring_seconds`;
    * `sequential`: each member in order for `ring_seconds`, the next when one does not
      answer, is busy or fails;
    * `round_robin`: like `sequential`, starting with the next member each call (the turn is
      kept in the call-control cache, so it starts over after a configuration change).

  An extension member rings its phones (not its forwarding or voicemail; one on do not
  disturb is skipped); an outside member goes out through its route's first trunk, and call
  admission checks the riskiest outside number of each step. When nobody answers, the call
  goes to the group's `no_answer` destination, or is refused.
  """
  alias QPBX.Telephony.{Cache, Destinations, Router}
  alias QPBX.Telephony.Call.Trail

  def route(group, caller, %{tenant: t} = ctx, hops) do
    if hops >= Router.max_hops() do
      Router.reject("NO_ANSWER")
    else
      final = no_answer(group, caller, ctx, hops)
      # The group's own steps play the hold music to the caller (not its no-answer destination).
      ctx = Map.put(ctx, :group_music, Map.get(group, :caller_hears) == "music")
      members = for m <- group.members, step = step(m, caller, ctx, t), do: step

      action = strategy(group, members, caller, ctx, final)
      Trail.via(action, %{type: "ring_group", id: group.id, name: group.name})
    end
  end

  defp strategy(group, members, caller, ctx, final) do
    case group.strategy do
      "all" ->
        ring(
          Enum.flat_map(members, & &1.legs),
          Enum.flat_map(members, & &1.outside),
          group.ring_seconds,
          caller,
          ctx,
          final,
          members |> Enum.map(& &1.exts) |> Enum.reduce(%{}, &Map.merge/2)
        )

      "round_robin" ->
        members |> rotate(Cache.next_turn(group.id)) |> chain(group, caller, ctx, final)

      _ ->
        chain(members, group, caller, ctx, final)
    end
  end

  defp no_answer(%{no_answer_type: nil}, _caller, _ctx, _hops), do: Router.reject("NO_ANSWER")

  defp no_answer(g, caller, ctx, hops),
    do:
      Destinations.route(
        %{type: g.no_answer_type, id: g.no_answer_id, number: g.no_answer_number},
        caller,
        ctx,
        hops + 1
      )

  # A member's legs, or nil when it cannot be rung (gone, on do not disturb, no phones).
  defp step(%{type: "extension", extension_id: id} = m, _caller, _ctx, t) do
    with %{dnd: false} = ext <- Cache.extension(t, :id, id),
         [_ | _] = legs <- Router.device_legs(ext, t),
         do: %{legs: legs, outside: [], seconds: m.ring_seconds, exts: %{ext.number => id}},
         else: (_ -> nil)
  end

  defp step(%{type: "external", number: n} = m, caller, ctx, _t) do
    case Router.outside_leg(n, caller, ctx) do
      [] -> nil
      legs -> %{legs: legs, outside: [n], seconds: m.ring_seconds, exts: %{}}
    end
  end

  defp step(_member, _caller, _ctx, _t), do: nil

  defp chain([], _group, _caller, _ctx, final), do: final

  defp chain([m | rest], group, caller, ctx, final),
    do:
      ring(
        m.legs,
        m.outside,
        m.seconds || group.ring_seconds,
        caller,
        ctx,
        chain(rest, group, caller, ctx, final),
        m.exts
      )

  defp ring([], _outside, _seconds, _caller, _ctx, next, _exts), do: next

  # `ring_exts`: the extensions rung by this step, number => id (the answering one's recording
  # rule applies).
  defp ring(legs, outside, seconds, caller, ctx, next, exts) do
    %{
      op: :dial,
      dial: Router.globals(caller) <> Enum.join(legs, ","),
      timeout: seconds,
      ring_exts: exts,
      music: ctx[:group_music] == true,
      # Members whose mobile app is woken first (QPBX.Telephony.PushWake.prepare/2).
      push_members: push_members(exts, ctx),
      trunk_call: Router.outside_meta(outside, ctx),
      busy: next,
      no_answer: next,
      failed: next
    }
    |> Router.without_outside(legs, caller, next)
  end

  defp push_members(exts, %{tenant: t}) do
    for {number, id} <- exts,
        %{push_wake: true} <- [Cache.extension(t, :id, id)],
        do: %{ext_id: id, number: number}
  end

  defp rotate([], _turn), do: []

  defp rotate(members, turn) do
    {a, b} = Enum.split(members, rem(turn, length(members)))
    b ++ a
  end
end
