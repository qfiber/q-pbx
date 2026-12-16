defmodule QPBX.Telephony.Destinations do
  @moduledoc """
  Sends a call to a destination (`QPBX.Core.Destination`): an extension (with its own
  forwarding and voicemail), straight to an extension's mailbox, a ring group
  (`QPBX.Telephony.RingGroups`), a call queue (`QPBX.Telephony.QueueFlow`), an announcement (a
  recording, then its next destination), a conference room, an outside number, or hang up.
  Returns the call process's next action, like the rest of `QPBX.Telephony.Router`. An unknown
  or missing destination refuses the call (unallocated number).
  """
  alias QPBX.Telephony.{Cache, Router}
  alias QPBX.Telephony.Call.Trail

  @doc """
  `dest`: `%{type, id, number}`; `caller` as in `Router`; `hops`: forwards so far (loops stop
  at the router's limit); `shown`: the tenant's number to present when the call goes out again
  (the number that was called), or nil.
  """
  def route(dest, caller, ctx, hops, shown \\ nil)

  def route(%{type: type, id: id}, caller, %{tenant: t} = ctx, hops, _shown)
      when type in ["extension", "voicemail"] do
    case Cache.extension(t, :id, id) do
      nil -> Router.reject("UNALLOCATED_NUMBER")
      ext when type == "extension" -> Router.ring_extension(ext, caller, ctx, hops)
      ext -> Router.voicemail(ext, :unavailable, Router.reject("NO_ANSWER"))
    end
  end

  # Open or closed now (the context's `now`, else the clock) in the tenant's time zone.
  def route(%{type: "time_condition", id: id}, caller, %{tenant: t} = ctx, hops, shown) do
    with true <- hops < Router.max_hops(),
         %{} = tc <- Enum.find(Map.get(t, :time_conditions, []), &(&1.id == id)) do
      now = Map.get(ctx, :now) || DateTime.utc_now()
      open = QPBX.Core.time_condition_open?(tc, Map.get(t, :holidays, []), now, t.tenant.timezone)

      dest =
        if open,
          do: %{type: tc.open_type, id: tc.open_id, number: tc.open_number},
          else: %{type: tc.closed_type, id: tc.closed_id, number: tc.closed_number}

      step = %{
        type: "time_condition",
        id: tc.id,
        name: tc.name,
        result: if(open, do: "open", else: "closed")
      }

      dest |> route(caller, ctx, hops + 1, shown) |> Trail.via(step)
    else
      false -> Router.reject("NO_ANSWER")
      nil -> Router.reject("UNALLOCATED_NUMBER")
    end
  end

  def route(%{type: "ring_group", id: id}, caller, %{tenant: t} = ctx, hops, _shown) do
    case Enum.find(Map.get(t, :ring_groups, []), &(&1.id == id)) do
      nil -> Router.reject("UNALLOCATED_NUMBER")
      group -> QPBX.Telephony.RingGroups.route(group, caller, ctx, hops)
    end
  end

  def route(%{type: "external", number: e164}, caller, ctx, hops, shown)
      when is_binary(e164) do
    if hops < Router.max_hops(),
      do: Router.outbound(e164, %{caller | external: shown || caller.external}, ctx),
      else: Router.reject("UNALLOCATED_NUMBER")
  end

  def route(%{type: "queue", id: id}, caller, %{tenant: t} = ctx, hops, shown) do
    case Enum.find(Map.get(t, :queues, []), &(&1.id == id)) do
      nil -> Router.reject("UNALLOCATED_NUMBER")
      # `shown`: what a call back to the caller shows (#53).
      q -> q |> queue(caller, ctx, hops) |> Map.put(:shown, shown)
    end
  end

  # A conference room: the call process asks for its PIN and joins (`QPBX.Telephony.ConferenceFlow`).
  def route(%{type: "conference", id: id}, _caller, %{tenant: t}, _hops, _shown) do
    case Enum.find(Map.get(t, :conferences, []), &(&1.id == id)) do
      nil -> Router.reject("UNALLOCATED_NUMBER")
      room -> %{op: :conference, room: room}
    end
  end

  # A menu: the call process plays it and routes the key pressed (`QPBX.Telephony.IvrFlow`).
  def route(%{type: "ivr", id: id}, caller, %{tenant: t}, hops, shown) do
    ivr = Enum.find(Map.get(t, :ivrs, []), &(&1.id == id))

    cond do
      is_nil(ivr) -> Router.reject("UNALLOCATED_NUMBER")
      hops >= Router.max_hops() -> Router.reject("NO_ANSWER")
      true -> %{op: :ivr, ivr: ivr, caller: caller, hops: hops, shown: shown}
    end
  end

  # An announcement: the call process plays it, then takes the next step (decided now, as a
  # queue's overflow is); no next destination ends the call.
  def route(%{type: "announcement", id: id}, caller, %{tenant: t} = ctx, hops, shown) do
    a = Enum.find(Map.get(t, :announcements, []), &(&1.id == id))

    cond do
      is_nil(a) ->
        Router.reject("UNALLOCATED_NUMBER")

      hops >= Router.max_hops() ->
        Router.reject("NO_ANSWER")

      true ->
        next =
          if a.next_type,
            do:
              route(
                %{type: a.next_type, id: a.next_id, number: a.next_number},
                caller,
                ctx,
                hops + 1,
                shown
              ),
            else: %{op: :reject, cause: "NORMAL_CLEARING"}

        %{op: :announcement, announcement: a, next: next}
    end
  end

  # An AI voice agent (`QPBX.Telephony.VoiceAgents`): the call process checks its address and dials
  # it; where the call goes without it is decided now.
  def route(%{type: "voice_agent", id: id}, caller, %{tenant: t} = ctx, hops, shown) do
    a = Enum.find(Map.get(t, :voice_agents, []), &(&1.id == id))

    cond do
      is_nil(a) ->
        Router.reject("UNALLOCATED_NUMBER")

      hops >= Router.max_hops() ->
        Router.reject("NO_ANSWER")

      true ->
        fallback = %{type: a.fallback_type, id: a.fallback_id, number: a.fallback_number}

        next =
          if a.fallback_type,
            do: route(fallback, caller, ctx, hops + 1, shown),
            else: Router.reject("NO_ANSWER")

        %{op: :voice_agent, agent: a, caller: caller, called: shown, next: next}
    end
  end

  # A fax box: received as a fax (QPBX.Fax), when the plan includes fax.
  def route(%{type: "fax_box", id: id}, _caller, %{tenant: t}, _hops, shown) do
    cond do
      is_nil(Enum.find(Map.get(t, :fax_boxes, []), &(&1.id == id))) ->
        Router.reject("UNALLOCATED_NUMBER")

      not QPBX.Core.plan_feature?(t.tenant, "fax") ->
        Router.reject("FACILITY_NOT_SUBSCRIBED")

      true ->
        %{op: :fax, box_id: id, number: shown}
    end
  end

  def route(%{type: "hangup"}, _caller, _ctx, _hops, _shown), do: Router.reject("NORMAL_CLEARING")
  def route(_dest, _caller, _ctx, _hops, _shown), do: Router.reject("UNALLOCATED_NUMBER")

  @doc "A number's (DID's) destination fields as a destination."
  def of_did(did),
    do: %{
      type: Map.get(did, :destination_type),
      id: Map.get(did, :destination_id),
      number: Map.get(did, :destination_number)
    }

  @doc """
  A call queue: the call process waits in it (`QPBX.Telephony.QueueFlow`); after the queue's
  longest wait, its overflow destination, or refused.
  """
  def queue(q, caller, ctx, hops) do
    overflow =
      if hops >= Router.max_hops() or is_nil(q.overflow_type),
        do: Router.reject("NO_ANSWER"),
        else:
          route(
            %{type: q.overflow_type, id: q.overflow_id, number: q.overflow_number},
            caller,
            ctx,
            hops + 1
          )

    %{op: :queue, queue: q, caller: caller, overflow: overflow}
  end
end
