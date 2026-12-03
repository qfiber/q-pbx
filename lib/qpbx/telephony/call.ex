defmodule QPBX.Telephony.Call do
  @moduledoc """
  One call: started when FreeSWITCH parks it, asks `Router` what to do, and walks the action
  tree over the event socket (bridge, then the busy / no answer / failed branch). Follows a
  transfer (FreeSWITCH re-parks the channel with a new destination after a REFER) and a 302
  redirect (up to 3 times) by routing the new destination with the same caller. Ends when
  the channel hangs up. A crash here ends this call only.
  """
  use GenServer, restart: :temporary

  @max_redirects 3
  require Logger

  alias QPBX.Telephony.{
    Cache,
    Calls,
    Cdrs,
    Destinations,
    IvrFlow,
    Parked,
    PushWake,
    Router,
    Voicemail,
    VoicemailFlow
  }

  alias QPBX.Telephony.Call.{Events, FaxCall, Recorder}
  alias QPBX.Telephony.ESL.Connection
  import QPBX.Telephony.Call.Lamps, only: [lamp: 6, caller_lamp: 2, lamps_off: 1]

  import QPBX.Telephony.Call.Limits,
    only: [admit_call: 3, admit_outbound: 2, limit_duration: 2, stop_talking: 1, safe_tenant: 1]

  def start_link(event),
    do: GenServer.start_link(__MODULE__, event, name: Calls.via(event["Unique-ID"]))

  # An answered call (after an IVR) hears this while the next phone rings: Israel's ring
  # tone, 400 Hz, one second on, three off.
  @ring_tone "%(1000,3000,400)"

  @impl true
  def init(event) do
    call = %{
      uuid: event["Unique-ID"],
      # Kamailio's tags on a call from outside; qpbx_* variables on a leg Q-PBX originated
      # (click-to-call), which no SIP request can set.
      source: source(event["variable_sip_h_X-QPBX-Source"] || event["variable_qpbx_source"]),
      tenant_id: event["variable_sip_h_X-QPBX-Tenant"] || event["variable_qpbx_tenant"],
      auth_user: event["variable_sip_h_X-QPBX-Auth-User"] || event["variable_qpbx_auth_user"],
      trunk_id: event["variable_sip_h_X-QPBX-Trunk"],
      destination: event["variable_qpbx_destination"] || event["Caller-Destination-Number"] || "",
      caller: event["Caller-Caller-ID-Number"],
      # The carrier marked the caller private (Privacy: id): the number is not to be shown.
      private: event["Caller-Privacy-Hide-Number"] == "true",
      caller_name: event["Caller-Caller-ID-Name"],
      sip_call_id: event["variable_sip_call_id"]
    }

    state = %{
      call: call,
      action: nil,
      pending: nil,
      caller_ext: nil,
      lamps: %{},
      # The tenant the call was routed in (for a carrier call, the number's).
      tenant_id: call.tenant_id,
      transfer_history: event["variable_transfer_history"],
      awaiting_transfer: false,
      redirects: 0,
      # Call admission: destinations already admitted (number => seconds left), and the
      # carrier call being timed for usage ({meta, bridged_at}).
      admitted: %{},
      talking: nil,
      # Voicemail (leaving a message or the mailbox menu): QPBX.Telephony.VoicemailFlow state.
      vm: nil,
      # An IVR menu playing: QPBX.Telephony.IvrFlow state.
      ivr: nil,
      # The tenant's hold music file (looked up on the first dial; false: none).
      hold: nil,
      # Another phone picked this call up while it rang (feature code): the ringing ends
      # without its no-answer step, and the call ends with that conversation.
      picked: false,
      # Parked (call parking): %{slot, parker, timer}; QPBX.Telephony.Parked holds the slot.
      parked: nil,
      # Recording (QPBX.Telephony.Call.Recorder): its rule, what is being recorded.
      rec: nil,
      # Receiving a fax (QPBX.Telephony.Call.FaxCall): %{box_id, number, path, at, done}.
      fax: nil,
      # Listening for a fax tone (a mixed extension): the fax and the usual steps.
      detect: nil,
      # Waking a mobile app first (QPBX.Telephony.PushWake).
      push: nil,
      # call.* events (QPBX.Telephony.Call.Events): direction, the current dial rings,
      # extensions rung, connected to someone.
      direction: nil,
      ringing: false,
      rung: [],
      answered: false,
      # The caller's own channel is answered (an IVR, a greeting): a dial then rings silently
      # for FreeSWITCH (no progress events), so call.ringing goes out when the dial starts.
      up: false,
      started_at: DateTime.utc_now()
    }

    {:ok, state, {:continue, :route}}
  end

  @impl true
  def handle_continue(:route, %{call: call} = s) do
    {action, tenant_id} = decide(call)
    s = %{s | tenant_id: tenant_id}
    # Its SIP messages are this tenant's (a carrier's call finds its tenant only here).
    QPBX.Telephony.Trace.Collector.claim(call.sip_call_id, tenant_id)
    Logger.info("call #{call.uuid}: #{call.source} #{call.caller} -> #{call.destination}")

    caller_ext =
      if call.source == :device,
        do: Router.caller_extension(safe_tenant(call.tenant_id), call.auth_user)

    # Lamps name a phone's caller by its extension, not its device login.
    call = if caller_ext, do: %{call | caller: caller_ext.number}, else: call
    s = Events.started(%{s | caller_ext: caller_ext, call: call}, action)

    for {app, arg} <- Cdrs.tags(call, tenant_id, call.caller),
        do: Connection.execute(call.uuid, app, arg, Ecto.UUID.generate())

    s =
      if caller_ext,
        do: lamp(s, caller_ext.number, caller_ext.domain, call.destination, "initiator", "early"),
        else: s

    # Concurrent call caps of the tenant (and of the calling extension) before anything rings.
    direction = if call.source == :trunk, do: :inbound, else: :internal

    case admit_call(s, direction, caller_ext && caller_ext.id) do
      :ok -> {:noreply, run(action, s)}
      {:reject, cause} -> {:noreply, run(%{op: :reject, cause: cause}, s)}
    end
  end

  @doc false
  # Calls.claim_ringing/3: a phone picks this call up while an extension rings for it.
  @impl true
  def handle_call({:claim, tid, ext_id}, _from, s) do
    if pickable?(s, tid, ext_id) do
      Logger.info("call #{s.call.uuid}: picked up while ringing")
      {:reply, {:ok, s.call.uuid}, s |> leave_current() |> Map.put(:picked, true)}
    else
      {:reply, :no, s}
    end
  end

  @doc false
  # A phone dialled this call's slot: it gives itself up (no timeout, no slot, no lamp) and
  # returns its channel for the phone to intercept.
  @impl true
  def handle_call(:unpark, _from, %{parked: %{slot: slot} = p} = s) do
    Process.cancel_timer(p.timer)
    Parked.release(s.tenant_id, slot)

    s =
      s
      |> lamp(slot, p.domain, s.call.caller, "recipient", "terminated")
      |> Events.retrieved(slot)

    {:reply, {:ok, s.call.uuid}, %{s | parked: nil, picked: true}}
  end

  def handle_call(:unpark, _from, s), do: {:reply, :no, s}

  @doc false
  # The API starts or stops recording (on demand only); `{:ok, recording?}`.
  @impl true
  def handle_call({:record, want}, _from, s) when want in [:start, :stop] do
    s =
      case {want, Recorder.recording?(s), s.rec} do
        {:start, false, %{mode: "on_demand"}} -> Recorder.toggle(s)
        {:stop, true, %{mode: "on_demand"}} -> Recorder.toggle(s)
        _ -> s
      end

    {:reply, {:ok, Recorder.recording?(s)}, s}
  end

  @doc false
  # Calls.summary/1: what the live-calls API shows.
  @impl true
  def handle_call(:summary, _from, s) do
    summary = %{
      call_id: s.call.uuid,
      tenant_id: s.tenant_id,
      direction: s.direction,
      from: s.call.caller,
      to: s.call.destination,
      extension_id: s.caller_ext && s.caller_ext.id,
      answered: s.answered,
      recording: Recorder.recording?(s),
      started_at: s.started_at
    }

    {:reply, summary, s}
  end

  @impl true
  def handle_info({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{ivr: ivr, pending: id} = s)
      when ivr != nil and id != nil do
    if e["Application-UUID"] == id,
      do: {:noreply, ivr_next(e, %{s | pending: nil})},
      else: {:noreply, s}
  end

  # The listening window is over: a fax tone heard makes it a fax, else the usual steps.
  def handle_info({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{detect: %{} = d, pending: id} = s)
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
  def handle_info({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{fax: %{} = fax, pending: id} = s)
      when id != nil do
    if e["Application-UUID"] == id do
      s = %{s | fax: FaxCall.finish(fax, e, s), pending: nil}
      Connection.hangup(s.call.uuid, "NORMAL_CLEARING")
      {:noreply, s}
    else
      {:noreply, s}
    end
  end

  def handle_info({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{vm: vm, pending: id} = s)
      when vm != nil and id != nil do
    if e["Application-UUID"] == id do
      {apps, vm} = VoicemailFlow.next(e, vm)
      {:noreply, flow(apps, %{s | vm: vm, pending: nil})}
    else
      {:noreply, s}
    end
  end

  # A woken phone registered, or its wait ran out (QPBX.Telephony.PushWake).
  def handle_info(:push_registered, s) do
    case PushWake.registered(s) do
      {:redial, s} -> {:noreply, dial(s.action, s)}
      {:noted, s} -> {:noreply, s}
    end
  end

  def handle_info(:push_timeout, s) do
    case PushWake.timeout(s) do
      {:redial, s} -> {:noreply, dial(s.action, s)}
      {:go_on, outcome, s} -> {:noreply, after_dial(outcome, s.action, s)}
      nil -> {:noreply, s}
    end
  end

  def handle_info({:push_woke, result}, s), do: {:noreply, PushWake.woke(s, result)}

  # Parked too long: back to the extension that parked it (its usual no-answer steps follow).
  def handle_info(:park_timeout, %{parked: %{slot: slot} = p} = s) do
    Parked.release(s.tenant_id, slot)
    Logger.info("call #{s.call.uuid}: not taken from slot #{slot}; back to #{p.parker}")
    s = lamp(s, slot, p.domain, s.call.caller, "recipient", "terminated")
    Connection.api("uuid_break #{s.call.uuid} all")
    s = %{s | parked: nil, pending: nil}

    case p.parker do
      nil -> {:noreply, run(%{op: :reject, cause: "NO_ANSWER"}, s)}
      number -> {:noreply, run(reroute(s, number), s)}
    end
  end

  def handle_info(:park_timeout, s), do: {:noreply, s}

  # Picked up: the interrupted ringing is not a no-answer.
  def handle_info({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{picked: true, pending: id} = s)
      when id != nil do
    if e["Application-UUID"] == id, do: {:noreply, %{s | pending: nil}}, else: {:noreply, s}
  end

  # Picked up, then that conversation ended: so does the call.
  def handle_info({:event, "CHANNEL_UNBRIDGE", _e}, %{picked: true} = s) do
    Connection.hangup(s.call.uuid, "NORMAL_CLEARING")
    {:noreply, s}
  end

  def handle_info({:event, "CHANNEL_EXECUTE_COMPLETE", e}, %{pending: id, action: action} = s)
      when id != nil do
    cond do
      e["Application-UUID"] != id ->
        {:noreply, s}

      # A REFER moved this channel: FreeSWITCH parks it again with the new destination.
      transferred?(e["variable_transfer_history"], s.transfer_history) ->
        s = s |> leave_current() |> Map.merge(%{pending: nil, awaiting_transfer: true})
        {:noreply, %{s | transfer_history: e["variable_transfer_history"]}}

      # The far end answered 302: route the new destination for the same caller.
      (target = redirect_target(e)) && outcome(e) != :answered && s.redirects < @max_redirects ->
        Logger.info("call #{s.call.uuid}: redirected to #{target}")
        s = s |> leave_current() |> Map.merge(%{pending: nil, redirects: s.redirects + 1})
        {:noreply, run(reroute(s, target), s)}

      true ->
        s = PushWake.dialled(%{s | pending: nil}, e)
        {:noreply, after_dial(outcome(e), action, stop_talking(s))}
    end
  end

  # Parked again after a transfer (or with a new destination): route it.
  def handle_info({:event, "CHANNEL_PARK", e}, s) do
    target = e["Caller-Destination-Number"]

    if s.awaiting_transfer or (target && target != s.call.destination) do
      Logger.info("call #{s.call.uuid}: transferred to #{target}")
      s = %{s | awaiting_transfer: false, call: %{s.call | destination: target}}
      s = Events.transferred(s, target)
      {:noreply, run(reroute(s, target), s)}
    else
      {:noreply, s}
    end
  end

  # The far end rings (or sends early media): call.ringing, once per dial.
  def handle_info({:event, name, _e}, s)
      when name in ["CHANNEL_PROGRESS", "CHANNEL_PROGRESS_MEDIA"],
      do: {:noreply, Events.ringing(s)}

  # Answered and connected: the extension rung is on a call (call waiting off makes it busy).
  # Connected to a carrier: its talk time counts from now (minute caps).
  def handle_info(
        {:event, "CHANNEL_BRIDGE", e},
        %{action: %{trunk_call: %{emergency: false} = meta}} = s
      ) do
    s = Events.answered(%{s | talking: {meta, DateTime.utc_now()}})
    {:noreply, s |> caller_lamp("confirmed") |> Recorder.connected(e)}
  end

  def handle_info({:event, "CHANNEL_BRIDGE", e}, %{action: %{ext_id: ext_id} = a} = s)
      when is_binary(ext_id) do
    Calls.mark_in_use(ext_id)

    s =
      s
      |> Events.answered()
      |> lamp(a.ext_number, a.domain, s.call.caller, "recipient", "confirmed")
      |> caller_lamp("confirmed")
      |> Recorder.connected(e)

    {:noreply, s}
  end

  def handle_info({:event, "CHANNEL_BRIDGE", e}, s),
    do: {:noreply, s |> Events.answered() |> caller_lamp("confirmed") |> Recorder.connected(e)}

  # *1 during a call recorded on demand.
  def handle_info({:event, "CUSTOM", %{"Event-Subclass" => "qpbx::record"}}, s),
    do: {:noreply, Recorder.toggle(s)}

  def handle_info({:event, "CHANNEL_HANGUP_COMPLETE", e}, s) do
    if s.vm, do: VoicemailFlow.hangup(s.vm, e)
    if s.ivr, do: IvrFlow.cleanup(s.ivr)
    # Hung up while the fax came in: what arrived is kept.
    if s.fax, do: FaxCall.finish(s.fax, e, s)
    s = s |> Recorder.finish() |> PushWake.hangup()
    {:stop, :normal, s |> Events.ended(e) |> stop_talking() |> lamps_off()}
  end

  def handle_info({:event, "CHANNEL_ANSWER", _e}, s), do: {:noreply, %{s | up: true}}

  def handle_info({:event, _name, _e}, s), do: {:noreply, s}

  ## Deciding

  # Returns the action and the tenant it was routed in.
  defp decide(call) do
    base = base_ctx()

    case Router.plan(call, Map.put(base, :tenant, Cache.tenant(call.tenant_id))) do
      {:tenant_needed, tid, did, caller} ->
        case Cache.tenant(tid) do
          nil -> {%{op: :reject, cause: "UNALLOCATED_NUMBER"}, nil}
          tenant -> {Router.plan_did(did, caller, Map.put(base, :tenant, tenant)), tid}
        end

      action ->
        {action, call.tenant_id}
    end
  rescue
    e ->
      Logger.error("call #{call.uuid}: routing failed: #{Exception.message(e)}")
      {%{op: :reject, cause: "NORMAL_TEMPORARY_FAILURE"}, call.tenant_id}
  end

  defp reroute(s, target) do
    Router.transfer(s.call, target, Map.put(base_ctx(), :tenant, Cache.tenant(s.tenant_id)))
  rescue
    e ->
      Logger.error("call #{s.call.uuid}: rerouting failed: #{Exception.message(e)}")
      %{op: :reject, cause: "NORMAL_TEMPORARY_FAILURE"}
  end

  defp ivr_next(e, %{ivr: ivr, action: a} = s) do
    tenant = Cache.tenant(s.tenant_id)

    case IvrFlow.next(e, ivr, tenant) do
      {:apps, apps, ivr} ->
        flow(apps, %{s | ivr: ivr})

      {:route, dest, hops} ->
        IvrFlow.cleanup(ivr)
        s = hold_music(s)
        tone = if ivr.ivr.connect_with == "music" && s.hold, do: s.hold, else: @ring_tone
        Connection.execute(s.call.uuid, "set", "transfer_ringback=#{tone}", Ecto.UUID.generate())
        ctx = Map.put(base_ctx(), :tenant, tenant)
        run(Destinations.route(dest, a.caller, ctx, hops, a.shown), %{s | ivr: nil})
    end
  rescue
    err ->
      Logger.error("call #{s.call.uuid}: IVR failed: #{Exception.message(err)}")
      run(%{op: :reject, cause: "NORMAL_TEMPORARY_FAILURE"}, %{s | ivr: nil})
  end

  # A ring group set to music: the caller hears the hold music instead of ringing, as early
  # media before an answer (ringback) or after one (transfer_ringback, e.g. after an IVR).
  # shortcut: a later step that is not the group's (its no-answer destination) keeps the music;
  # unset ringback per step if that ever matters.
  defp music_while_ringing(%{music: true}, %{hold: path} = s) when is_binary(path) do
    for var <- ~w(ringback transfer_ringback),
        do: Connection.execute(s.call.uuid, "set", "#{var}=#{path}", Ecto.UUID.generate())

    :ok
  end

  defp music_while_ringing(_action, _s), do: :ok

  # Callers on hold hear the tenant's hold music (both legs: either side may hold).
  defp hold_music(%{hold: nil, tenant_id: tid} = s) when is_binary(tid) do
    case QPBX.Telephony.Prompts.hold_file(tid) do
      nil ->
        %{s | hold: false}

      path ->
        Connection.execute(s.call.uuid, "export", "hold_music=#{path}", Ecto.UUID.generate())
        %{s | hold: path}
    end
  rescue
    e ->
      Logger.error("call #{s.call.uuid}: hold music lookup failed: #{Exception.message(e)}")
      %{s | hold: false}
  end

  defp hold_music(s), do: s

  defp base_ctx, do: %{platform: Cache.platform(), dids: Cache.dids(), in_use: Calls.in_use()}

  # The extension this call was ringing or connected to is no longer part of it.
  defp leave_current(%{action: %{ext_id: ext_id} = a} = s) when is_binary(ext_id) do
    Registry.unregister(QPBX.Telephony.InUse, ext_id)
    lamp(s, a.ext_number, a.domain, s.call.caller, "recipient", "terminated")
  end

  defp leave_current(s), do: s

  # FreeSWITCH appends to transfer_history on every transfer of the channel.
  defp transferred?(nil, _seen), do: false
  defp transferred?(history, seen), do: history != seen

  defp redirect_target(e) do
    case e["variable_sip_redirect_contact_user_0"] do
      user when is_binary(user) and user != "" -> user
      _ -> nil
    end
  end

  ## Doing

  # Q-PBX decided something about the call (an incoming call rule): the call record keeps it.
  defp run(%{op: :note, note: note, next: next}, s) do
    Connection.execute(s.call.uuid, "set", "qpbx_note=#{note}", Ecto.UUID.generate())
    run(next, s)
  end

  # Refused by Q-PBX for a reason the caller is told (a dial rule): the call record keeps it.
  defp run(%{op: :reject, say: prompt, cause: cause} = a, s) do
    Connection.execute(s.call.uuid, "set", "qpbx_note=#{a.note}", Ecto.UUID.generate())

    if rule = a[:dial_rule] do
      QPBX.Core.audit(
        {:system, "dial rules"},
        "call.blocked",
        %QPBX.Core.Tenant{id: s.tenant_id},
        %{
          number: s.call.destination,
          from: s.caller_ext && s.caller_ext.number,
          rule: rule.name || rule.pattern,
          rule_id: rule.id
        }
      )
    end

    say_unanswered(prompt, cause, s)
  end

  defp run(%{op: :reject, cause: cause}, s) do
    Connection.hangup(s.call.uuid, cause)
    %{s | action: nil}
  end

  # The extension's mailbox takes a message; without one the call ends as it would have.
  defp run(%{op: :voicemail} = a, s) do
    case mailbox(s.tenant_id, a.ext_id) do
      # No mailbox and nowhere else to go: the caller is told, then refused as before.
      nil when is_map_key(a, :otherwise) and a.otherwise.op == :reject ->
        say_unanswered("voicemail/vm-not_available_no_voicemail.wav", a.otherwise.cause, s)

      nil ->
        run(a.otherwise, s)

      mb ->
        tenant = safe_tenant(s.tenant_id)

        info = %{
          caller_number: s.call.caller,
          caller_name: s.call.caller_name,
          extension_number: a.ext_number,
          locale: tenant && tenant.tenant.locale,
          reason: a.reason
        }

        {apps, vm} = VoicemailFlow.leave(mb, info)
        flow(apps, %{s | vm: vm, action: a})
    end
  end

  # *97: the calling phone's own mailbox, behind its PIN.
  defp run(%{op: :voicemail_menu} = a, s) do
    case s.caller_ext && mailbox(s.tenant_id, s.caller_ext.id) do
      nil ->
        run(%{op: :reject, cause: "UNALLOCATED_NUMBER"}, s)

      mb ->
        {apps, vm} = VoicemailFlow.menu(mb)
        flow(apps, %{s | vm: vm, action: a})
    end
  end

  # *28<code>: switches the time condition, then says which way ("enabled": closed now).
  defp run(%{op: :toggle_time_condition, code: code}, s) do
    scope = %QPBX.Core.Scope{kind: :tenant, tenant_id: s.tenant_id}
    who = {:system, "phone #{s.caller_ext && s.caller_ext.number} (office closed, #{code})"}

    prompt =
      case QPBX.Core.toggle_time_condition(scope, code, who) do
        {:ok, %{override: nil}} -> "ivr/ivr-disabled.wav"
        {:ok, _} -> "ivr/ivr-enabled.wav"
        _ -> "ivr/ivr-no_route_destination.wav"
      end

    say(prompt, s)
  end

  # An IVR menu: plays, collects keys, then routes (ivr_next/2).
  defp run(%{op: :fax} = a, s) do
    {apps, fax} = FaxCall.start(a, s)
    flow(apps, %{s | fax: fax, action: a})
  end

  # A mixed extension: listens for a fax tone first (QPBX.Telephony.Call.FaxCall).
  defp run(%{op: :fax_detect} = a, s),
    do: flow(FaxCall.detect(@ring_tone), %{s | detect: a, action: a})

  defp run(%{op: :ivr} = a, s) do
    {apps, ivr} = IvrFlow.start(a, s.tenant_id)
    flow(apps, %{s | ivr: ivr, action: a})
  end

  # A feature code changing the calling extension (do not disturb, forwarding): said back.
  defp run(%{op: :feature, change: {field, value}}, %{caller_ext: %{id: ext_id}} = s) do
    scope = %QPBX.Core.Scope{kind: :tenant, tenant_id: s.tenant_id}
    who = {:system, "phone #{s.caller_ext.number} (feature code)"}

    prompt =
      with %{} = ext <- QPBX.Core.get_extension!(scope, ext_id),
           value = if(value == :toggle, do: not ext.dnd, else: value),
           {:ok, _} <- QPBX.Core.update_extension(scope, ext, %{field => value}, who) do
        if value in [nil, false], do: "ivr/ivr-disabled.wav", else: "ivr/ivr-enabled.wav"
      else
        # Refused (forwarding to itself, a number it may not use): an invalid entry.
        _ -> "ivr/ivr-that_was_an_invalid_entry.wav"
      end

    say(prompt, s)
  end

  defp run(%{op: :feature}, s), do: run(%{op: :reject, cause: "CALL_REJECTED"}, s)

  # A feature code picking up a ringing call: this channel takes the caller's (intercept).
  defp run(%{op: :pickup, ext_id: ext_id}, s) do
    case Calls.claim_ringing(s.tenant_id, ext_id, s.call.uuid) do
      {:ok, uuid} ->
        for {app, arg} <- [{"answer", ""}, {"intercept", uuid}],
            do: Connection.execute(s.call.uuid, app, arg, Ecto.UUID.generate())

        %{s | action: nil}

      :none ->
        run(%{op: :reject, cause: "UNALLOCATED_NUMBER"}, s)
    end
  end

  # Parked (a transfer to the park number or a slot): hold music in a slot, its lamp lit, a
  # timer back to whoever parked it (the extension this call was connected to).
  defp run(%{op: :park, slot: slot, slots: slots, lot: lot}, s) do
    parker = (s.action || %{})[:ext_number]
    domain = (s.action || %{})[:domain] || tenant_domain(s.tenant_id)
    info = %{caller: s.call.caller, parker: parker, since: DateTime.utc_now()}

    case Parked.claim(s.tenant_id, slot, slots, info) do
      {:ok, slot} ->
        Logger.info("call #{s.call.uuid}: parked in #{slot} by #{parker}")
        s = hold_music(s)
        sound = s.hold || "tone_stream://%(200,9800,440);loops=-1"
        id = Ecto.UUID.generate()
        Connection.execute(s.call.uuid, "endless_playback", sound, id)
        timer = Process.send_after(self(), :park_timeout, lot.timeout_seconds * 1000)

        %{
          s
          | pending: id,
            action: %{op: :park},
            parked: %{slot: slot, parker: parker, timer: timer, domain: domain}
        }
        |> lamp(slot, domain, s.call.caller, "recipient", "confirmed")
        |> Events.parked(slot)

      _full_or_taken when is_binary(parker) ->
        run(reroute(s, parker), s)

      _ ->
        run(%{op: :reject, cause: "NORMAL_TEMPORARY_FAILURE"}, s)
    end
  end

  # A phone dialled a slot: it takes the parked call (intercept).
  defp run(%{op: :retrieve, slot: slot}, s) do
    with pid when is_pid(pid) <- Parked.holder(s.tenant_id, slot),
         {:ok, uuid} <- safe_unpark(pid) do
      for {app, arg} <- [{"answer", ""}, {"intercept", uuid}],
          do: Connection.execute(s.call.uuid, app, arg, Ecto.UUID.generate())

      %{s | action: nil}
    else
      _ -> run(%{op: :reject, cause: "UNALLOCATED_NUMBER"}, s)
    end
  end

  # A dial to a carrier passes call admission first (once per destination number).
  defp run(%{op: :dial, trunk_call: %{} = meta} = action, s) do
    # A call to a carrier is outbound in its CDR, also when admission refuses it.
    Connection.execute(s.call.uuid, "set", "qpbx_direction=outbound", Ecto.UUID.generate())

    case admit_outbound(meta, s) do
      {:ok, left, s} ->
        dial(limit_duration(action, left), s)

      {:reject, cause, s} ->
        run(%{op: :reject, cause: cause}, s)
    end
  end

  defp run(%{op: :dial} = action, s), do: dial(action, s)

  # A message as early media (not answered: no call record as answered, no charge to an outside
  # caller), then the call is refused with `cause`.
  defp say_unanswered(prompt, cause, s) do
    # sleep and playback are paced by the caller's audio: a phone that sends none would hold
    # the call; it ends after 20 seconds whatever happens.
    for {app, arg} <- [
          {"sched_hangup", "+20 #{cause}"},
          {"pre_answer", ""},
          {"sleep", "500"},
          {"playback", prompt},
          {"hangup", cause}
        ],
        do: Connection.execute(s.call.uuid, app, arg, Ecto.UUID.generate(), lock: true)

    %{s | action: nil}
  end

  # Answers, says one prompt (a feature code's result) and hangs up.
  defp say(prompt, s) do
    for {app, arg} <- [
          {"sched_hangup", "+20 NORMAL_CLEARING"},
          {"answer", ""},
          {"sleep", "500"},
          {"playback", prompt},
          {"hangup", "NORMAL_CLEARING"}
        ],
        do: Connection.execute(s.call.uuid, app, arg, Ecto.UUID.generate(), lock: true)

    %{s | action: nil}
  end

  # Ringing (a dial under way, not answered) for that extension, or any, in that tenant; never
  # a call out to a carrier.
  defp pickable?(%{tenant_id: tid, answered: false, picked: false, pending: p} = s, tid, ext_id)
       when p != nil do
    action = s.action || %{}

    action[:op] == :dial and is_nil(action[:trunk_call]) and
      (is_nil(ext_id) or action[:ext_id] == ext_id)
  end

  defp pickable?(_s, _tid, _ext_id), do: false

  defp safe_unpark(pid) do
    GenServer.call(pid, :unpark, 2_000)
  catch
    :exit, _ -> :no
  end

  defp tenant_domain(tid) do
    case Cache.tenant(tid) do
      %{tenant: %{sip_domain: d}} -> d
      _ -> nil
    end
  end

  defp mailbox(nil, _ext_id), do: nil

  defp mailbox(tid, ext_id) do
    Voicemail.mailbox_system(tid, ext_id)
  rescue
    e ->
      Logger.error("voicemail: mailbox lookup failed: #{Exception.message(e)}")
      nil
  end

  # Sends the voicemail flow's applications in order; the last one's completion is the next step.
  defp flow([], s), do: s

  defp flow(apps, s) do
    uuid = s.call.uuid

    id =
      Enum.reduce(apps, nil, fn {app, arg}, _ ->
        id = Ecto.UUID.generate()
        Connection.execute(uuid, app, arg, id)
        id
      end)

    %{s | pending: id}
  end

  defp dial(%{op: :dial} = action, s) do
    s =
      if action[:ext_number],
        do: lamp(s, action.ext_number, action.domain, s.call.caller, "recipient", "early"),
        else: s

    case PushWake.prepare(action, s) do
      # A ring group waking its members' apps: the dial waits for one (or the wait's end).
      {:hold, action, s} -> %{s | action: action}
      {action, s} -> bridge(action, s)
    end
  end

  defp bridge(action, s) do
    uuid = s.call.uuid
    id = Ecto.UUID.generate()
    s = s |> hold_music() |> Recorder.prepare(action)
    Connection.execute(uuid, "set", "call_timeout=#{action.timeout}", Ecto.UUID.generate())
    music_while_ringing(action, s)

    case Connection.execute(uuid, "bridge", action.dial, id) do
      {:ok, _} ->
        Events.dialing(%{s | action: action, pending: id})

      {:error, reason} ->
        Logger.error("call #{uuid}: bridge not started: #{inspect(reason)}")
        run(action.failed, s)
    end
  end

  # A push extension's dial: it may wait for the woken phone and dial again.
  defp after_dial(outcome, action, %{push: %{}} = s) do
    case PushWake.after_dial(outcome, s) do
      {:go_on, s} -> after_dial(outcome, action, s)
      {:redial, s} -> dial(action, s)
      {:wait, s} -> %{s | action: action}
    end
  end

  defp after_dial(:answered, _action, s) do
    # The call happened; when the bridge ends, so does the call.
    Connection.hangup(s.call.uuid, "NORMAL_CLEARING")
    s
  end

  defp after_dial(:cancelled, _action, s), do: s

  defp after_dial(outcome, action, s) do
    # Not answered there: that extension's lamp goes off before the next step.
    s =
      if action[:ext_number],
        do: lamp(s, action.ext_number, action.domain, s.call.caller, "recipient", "terminated"),
        else: s

    run(Map.fetch!(action, outcome), s)
  end

  @doc false
  # What a finished bridge means for the next step.
  def outcome(e) do
    case e["variable_originate_disposition"] || e["variable_DIALSTATUS"] do
      d when d in ["SUCCESS", "ANSWER"] ->
        :answered

      d when d in ["USER_BUSY", "CALL_REJECTED", "BUSY"] ->
        :busy

      d
      when d in [
             "NO_ANSWER",
             "NO_USER_RESPONSE",
             "ALLOTTED_TIMEOUT",
             "USER_NOT_REGISTERED",
             "SUBSCRIBER_ABSENT",
             "NOANSWER"
           ] ->
        :no_answer

      d when d in ["ORIGINATOR_CANCEL", "CANCEL"] ->
        :cancelled

      _ ->
        :failed
    end
  end

  defp source("device"), do: :device
  defp source("trunk"), do: :trunk
  defp source(_), do: :unknown
end
