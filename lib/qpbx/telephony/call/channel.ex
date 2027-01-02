defmodule QPBX.Telephony.Call.Channel do
  @moduledoc """
  The channel's events for the call process (`QPBX.Telephony.Call.handle_info/2`, in the same
  order): an application completed (IVR, fax tone window, fax, voicemail, a dial), a push
  wake-up, the park timer, a pickup, a transfer, ringing, bridging, recording on demand and
  the hangup.
  """
  require Logger

  alias QPBX.Telephony.Call
  alias QPBX.Telephony.Call.{Events, FaxCall, Reach, Recorder, Trail}

  alias QPBX.Telephony.{
    CallbackFlow,
    Calls,
    ConferenceFlow,
    IvrFlow,
    Parked,
    PushJoin,
    PushWake,
    QueueFlow,
    Rooms,
    VoicemailFlow
  }

  alias QPBX.Telephony.ESL.Connection
  import QPBX.Telephony.Call.Lamps, only: [lamp: 6, caller_lamp: 2, lamps_off: 1]
  import QPBX.Telephony.Call.Limits, only: [start_talking: 2, stop_talking: 1]

  import QPBX.Telephony.Call.Routing,
    only: [
      reroute: 2,
      leave_current: 1,
      transferred: 3,
      transferred?: 2,
      redirect_target: 2
    ]

  import QPBX.Telephony.Call.Steps,
    only: [run: 2, dial: 2, after_dial: 3, flow: 2, ivr_next: 2, announced: 2]

  @max_redirects 3

  @doc "Handles one message to the call process; `{:noreply, s}` or `{:stop, :normal, s}`."
  def handle(message, s)

  def handle({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{ivr: ivr, pending: id} = s)
      when ivr != nil and id != nil do
    if e["Application-UUID"] == id,
      do: {:noreply, ivr_next(e, %{s | pending: nil})},
      else: {:noreply, s}
  end

  # An announcement ended (or was skipped): its next step.
  def handle({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{played: %{} = next, pending: id} = s)
      when id != nil do
    if e["Application-UUID"] == id,
      do: {:noreply, announced(next, %{s | played: nil, pending: nil})},
      else: {:noreply, s}
  end

  # The listening window is over: a fax tone heard makes it a fax, else the usual steps.
  def handle({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{detect: %{} = d, pending: id} = s)
      when id != nil do
    if e["Application-UUID"] == id do
      heard = FaxCall.tone_heard?(s.call.uuid)
      Logger.info("call #{s.call.uuid}: #{if heard, do: "fax tone heard", else: "no fax tone"}")
      {:noreply, run(if(heard, do: d.fax, else: d.otherwise), %{s | detect: nil, pending: nil})}
    else
      {:noreply, s}
    end
  end

  # The fax is in (or the sender gave up): handed to QPBX.Fax, then the call ends.
  def handle({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{fax: %{} = fax, pending: id} = s)
      when id != nil do
    if e["Application-UUID"] == id do
      s = %{s | fax: FaxCall.finish(fax, e, s), pending: nil}
      Connection.hangup(s.call.uuid, "NORMAL_CLEARING")
      {:noreply, s}
    else
      {:noreply, s}
    end
  end

  def handle({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{conf: conf, pending: id} = s)
      when conf != nil and id != nil do
    if e["Application-UUID"] == id do
      {apps, conf} = ConferenceFlow.next(e, conf)
      apps = Rooms.place(apps, conf.room, s.call.media)
      {:noreply, flow(apps, %{s | conf: conf, pending: nil})}
    else
      {:noreply, s}
    end
  end

  def handle({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{pin: %{}, pending: id} = s)
      when id != nil do
    if e["Application-UUID"] == id,
      do: {:noreply, QPBX.Telephony.DialPinFlow.next(e, %{s | pending: nil})},
      else: {:noreply, s}
  end

  def handle({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{wakeup: %{}, pending: id} = s)
      when id != nil do
    if e["Application-UUID"] == id,
      do: {:noreply, QPBX.Telephony.WakeupFlow.next(e, %{s | pending: nil})},
      else: {:noreply, s}
  end

  def handle({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{vm: vm, pending: id} = s)
      when vm != nil and id != nil do
    if e["Application-UUID"] == id do
      {apps, vm} = VoicemailFlow.next(e, vm)
      {:noreply, flow(apps, %{s | vm: vm, pending: nil})}
    else
      {:noreply, s}
    end
  end

  # Waiting in a queue: the music or an agent's dial ended (QPBX.Telephony.QueueFlow).
  def handle({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{queue: %{} = _q, pending: id} = s)
      when id != nil do
    if e["Application-UUID"] == id,
      do: {:noreply, QueueFlow.completed(e, %{s | pending: nil})},
      else: {:noreply, s}
  end

  # A key pressed while waiting in a queue: it may ask to be called back (#53).
  def handle({:event, "DTMF", e}, %{queue: %{agent: nil}} = s),
    do: {:noreply, CallbackFlow.key(e["DTMF-Digit"], s)}

  def handle(:queue_callback, %{queue: %{agent: nil}} = s),
    do: {:noreply, CallbackFlow.open(s)}

  def handle(:queue_callback, s), do: {:noreply, s}

  def handle({:queue_offer, agents}, s), do: {:noreply, QueueFlow.offer(agents, s)}
  def handle(:queue_timeout, %{queue: %{}} = s), do: {:noreply, QueueFlow.timeout(s)}
  def handle(:queue_timeout, s), do: {:noreply, s}
  def handle(:queue_announce, %{queue: %{}} = s), do: {:noreply, QueueFlow.announce(s)}
  def handle(:queue_announce, s), do: {:noreply, s}

  # The queues' process restarted: join again.
  def handle({:DOWN, ref, :process, _, _}, %{queue: %{engine: ref}} = s) do
    Process.send_after(self(), :queue_rejoin, 200)
    {:noreply, s}
  end

  def handle(:queue_rejoin, %{queue: %{}} = s), do: {:noreply, QueueFlow.rejoin(s)}
  def handle(:queue_rejoin, s), do: {:noreply, s}

  # An agent answered an offer: the queue learns who, then the usual connected steps.
  def handle({:event, "CHANNEL_BRIDGE", e} = m, %{queue: %{offer: [_ | _]}} = s),
    do: handle(m, QueueFlow.bridged(e, s))

  # A supervisor listens to this call (QPBX.Telephony.Listen): its path says so.
  def handle({:listened, by, mode}, s),
    do: {:noreply, Trail.add(s, %{type: "listened", number: by, mode: mode})}

  # One of its extensions is on an emergency call now.
  def handle(:emergency, s), do: {:noreply, Recorder.protect(s)}

  # A woken phone registered, or its wait ran out (QPBX.Telephony.PushWake).
  def handle({:push_registered, login}, s) do
    case PushWake.registered(s, login) do
      {:redial, s} -> {:noreply, dial(s.action, s)}
      {:noted, s} -> {:noreply, s}
    end
  end

  def handle(:push_timeout, s) do
    case PushWake.timeout(s) do
      {:redial, s} -> {:noreply, dial(s.action, s)}
      {:go_on, outcome, s} -> {:noreply, after_dial(outcome, s.action, s)}
      nil -> {:noreply, s}
    end
  end

  def handle({:push_woke, result}, s), do: {:noreply, PushWake.woke(s, result)}

  def handle({:push_leg, leg, body}, s) do
    case PushWake.leg_result(leg, body, s) do
      {:go_on, outcome, s} -> {:noreply, after_dial(outcome, s.action, s)}
      {:noted, s} -> {:noreply, s}
    end
  end

  # A woken app took the call from the dial: that one's end means nothing, the conversation's does.
  def handle({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{joined: {_, _}, pending: id} = s)
      when id != nil do
    if e["Application-UUID"] == id, do: {:noreply, %{s | pending: nil}}, else: {:noreply, s}
  end

  def handle({:event, "CHANNEL_UNBRIDGE", e}, %{joined: {:on, _}} = s),
    do: {:noreply, PushJoin.ended(s, e)}

  # Parked too long: back to the extension that parked it (its usual no-answer steps follow).
  def handle(:park_timeout, %{parked: %{slot: slot} = p} = s) do
    Parked.release(s.tenant_id, slot)
    Logger.info("call #{s.call.uuid}: not taken from slot #{slot}; back to #{p.parker}")
    s = lamp(s, slot, p.domain, s.call.caller, "recipient", "terminated")
    Connection.api(s.call.uuid, "uuid_break #{s.call.uuid} all")
    s = Trail.add(%{s | parked: nil, pending: nil}, %{type: "park_timeout", to: p.parker})

    case p.parker do
      nil -> {:noreply, run(%{op: :reject, cause: "NO_ANSWER"}, s)}
      number -> {:noreply, run(reroute(s, number), s)}
    end
  end

  def handle(:park_timeout, s), do: {:noreply, s}

  # Picked up: the interrupted ringing is not a no-answer.
  def handle({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{picked: true, pending: id} = s)
      when id != nil do
    if e["Application-UUID"] == id, do: {:noreply, %{s | pending: nil}}, else: {:noreply, s}
  end

  # Picked up, then that conversation ended: so does the call.
  def handle({:event, "CHANNEL_UNBRIDGE", _e}, %{picked: true} = s) do
    Connection.hangup(s.call.uuid, "NORMAL_CLEARING")
    {:noreply, s}
  end

  def handle({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{pending: id, action: action} = s)
      when id != nil do
    cond do
      e["Application-UUID"] != id ->
        {:noreply, s}

      # A REFER moved this channel: FreeSWITCH parks it again with the new destination.
      transferred?(e["variable_transfer_history"], s.transfer_history) ->
        # Moved while it rang: its app stops ringing too.
        s = s |> PushWake.over("answered_elsewhere") |> leave_current()
        s = Map.merge(s, %{pending: nil, awaiting_transfer: true})
        {:noreply, %{s | transfer_history: e["variable_transfer_history"]}}

      # The far end answered 302: route the new destination for the same caller.
      (target = redirect_target(e, action)) && Call.outcome(e) != :answered &&
          s.redirects < @max_redirects ->
        Logger.info("call #{s.call.uuid}: redirected to #{target}")
        s = s |> PushWake.over("answered_elsewhere") |> leave_current()
        s = Map.merge(s, %{pending: nil, redirects: s.redirects + 1})
        {:noreply, run(reroute(s, target), Trail.result(s, :redirected, %{to: target}))}

      true ->
        s = PushWake.dialled(%{s | pending: nil}, e)
        {:noreply, after_dial(Call.outcome(e), action, stop_talking(s))}
    end
  end

  # Parked again after a transfer (or with a new destination): route it.
  def handle({:event, "CHANNEL_PARK", e}, s) do
    target = e["Caller-Destination-Number"]

    if s.awaiting_transfer or (target && target != s.call.destination) do
      Logger.info("call #{s.call.uuid}: transferred to #{target}")
      # Back from the dialplan, with its park timer again.
      Call.take(s.call.uuid)
      Reach.cap(s)
      s = %{s | awaiting_transfer: false, call: %{s.call | destination: target}}
      s = s |> Events.transferred(target) |> Trail.add(%{type: "transfer", to: target})
      {:noreply, run(transferred(s, target, e), s)}
    else
      {:noreply, s}
    end
  end

  # The far end rings (or sends early media): call.ringing, once per dial.
  def handle({:event, name, _e}, s)
      when name in ["CHANNEL_PROGRESS", "CHANNEL_PROGRESS_MEDIA"],
      do: {:noreply, Events.ringing(s)}

  # Answered and connected: the extension rung is on a call (call waiting off makes it busy).
  # Connected to a carrier: its talk time counts from now (minute caps).
  def handle(
        {:event, "CHANNEL_BRIDGE", e},
        %{action: %{trunk_call: %{emergency: false} = meta}} = s
      ) do
    uncap_playback(meta, e)

    {:noreply,
     s
     |> Trail.answered(e)
     |> start_talking(meta)
     |> Events.answered()
     |> caller_busy()
     |> caller_lamp("confirmed")
     |> Recorder.connected(e)}
  end

  def handle({:event, "CHANNEL_BRIDGE", e}, %{action: %{ext_id: ext_id} = a} = s)
      when is_binary(ext_id) do
    Calls.mark_in_use(ext_id)

    s =
      s
      |> Trail.answered(e)
      |> caller_busy()
      |> Events.answered()
      |> lamp(a.ext_number, a.domain, s.call.caller, "recipient", "confirmed")
      |> caller_lamp("confirmed")
      |> Recorder.connected(e)

    {:noreply, s}
  end

  def handle({:event, "CHANNEL_BRIDGE", e}, s),
    do:
      {:noreply,
       s
       |> Trail.answered(e)
       |> caller_busy()
       |> Events.answered()
       |> caller_lamp("confirmed")
       |> Recorder.connected(e)}

  # *1 during a call recorded on demand.
  def handle({:event, "CUSTOM", %{"Event-Subclass" => "qpbx::record"}}, s),
    do: {:noreply, Recorder.toggle(s)}

  def handle({:event, "CHANNEL_HANGUP_COMPLETE", e}, s) do
    if s.vm, do: VoicemailFlow.hangup(s.vm, e)
    if s.ivr, do: IvrFlow.cleanup(s.ivr)
    # Hung up while the fax came in: what arrived is kept.
    if s.fax, do: FaxCall.finish(s.fax, e, s)
    s = QueueFlow.hangup(s)
    s = s |> Recorder.finish() |> PushWake.hangup()

    {:stop, :normal,
     s |> Events.ended(e) |> Reach.ended(e) |> stop_talking() |> lamps_off() |> Trail.store()}
  end

  def handle({:event, "CHANNEL_ANSWER", _e}, s), do: {:noreply, %{s | up: true}}

  def handle({:event, _name, _e}, s), do: {:noreply, s}

  # A phone talking on a call it placed is on a call too (call waiting off: busy; a queue does
  # not offer it a call). Its entry goes when this process ends.
  defp caller_busy(%{caller_ext: %{id: id}} = s) when is_binary(id) do
    Calls.mark_in_use(id)
    s
  end

  defp caller_busy(s), do: s

  # The 30-second cap on the recording played before connecting (#29) stays on the called
  # party's channel; cleared, so hold music played to them later is not cut.
  defp uncap_playback(%{announce: id}, e) when is_binary(id) do
    with b when is_binary(b) <- e["Other-Leg-Unique-ID"] || e["Bridge-B-Unique-ID"],
         do: Connection.api(b, "uuid_setvar #{b} playback_timeout_sec")
  end

  defp uncap_playback(_meta, _e), do: :ok
end
