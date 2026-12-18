defmodule QPBX.Telephony.Call.Steps do
  @moduledoc """
  Doing, for the call process (`QPBX.Telephony.Call`): runs an action from `Router` over the
  event socket (reject, voicemail, fax, IVR, dial and bridge) and picks the next step when a
  dial ends. Feature codes and parking are in `QPBX.Telephony.Call.Features`.
  """
  require Logger

  alias QPBX.Telephony.{
    Answer,
    Cache,
    ConferenceFlow,
    Destinations,
    IvrFlow,
    Paging,
    Prompts,
    PushWake,
    Rooms,
    Router,
    Voice,
    VoiceAgents,
    Voicemail,
    VoicemailFlow
  }

  alias QPBX.Telephony.Call.{EmergencyLocation, Events, FaxCall, Features, Reach, Recorder, Trail}
  alias QPBX.Telephony.ESL.Connection
  alias QPBX.Telephony.Router.Helpers
  import QPBX.Telephony.Call.Lamps, only: [lamp: 6]
  import QPBX.Telephony.Call.Limits, only: [admit_outbound: 2, limit_duration: 2, safe_tenant: 1]
  import QPBX.Telephony.Call.Routing, only: [base_ctx: 0]
  import QPBX.Telephony.Router.Helpers, only: [fs_text: 1]

  @doc "What an answered call hears while the next phone rings: its company's ring tone."
  def ring_tone(%{tenant_id: tid}) do
    tenant = Cache.tenant(tid)
    QPBX.Core.ring_tone((tenant && tenant.rule) || Cache.platform().default_rule)
  end

  @doc "Runs one action of the call's tree; returns the call state."
  def run(action, s)

  # What routing went through to get here (a number, a time condition, a ring group).
  def run(%{via: steps} = a, s), do: a |> Map.delete(:via) |> run(Trail.add(s, steps))

  # The number called has its own hold music.
  def run(%{hold_prompt: id} = a, s), do: a |> Map.delete(:hold_prompt) |> run(hold_music(s, id))

  # Q-PBX decided something about the call (an incoming call rule): the call record keeps it.
  def run(%{op: :note, note: note, next: next}, s) do
    Connection.execute(s.call.uuid, "set", "qpbx_note=#{fs_text(note)}", Ecto.UUID.generate())
    run(next, s)
  end

  # Refused by Q-PBX for a reason the caller is told (a dial rule): the call record keeps it.
  def run(%{op: :reject, say: prompt, cause: cause} = a, s) do
    Connection.execute(s.call.uuid, "set", "qpbx_note=#{fs_text(a.note)}", Ecto.UUID.generate())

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

    say_unanswered(prompt, cause, s, rule && (rule.name || rule.pattern))
  end

  def run(%{op: :reject, cause: cause}, s) do
    Connection.hangup(s.call.uuid, cause)
    Trail.add(%{s | action: nil}, %{type: "refused", cause: cause})
  end

  # The extension's mailbox takes a message; without one the call ends as it would have.
  def run(%{op: :voicemail} = a, s) do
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

        {apps, vm} = VoicemailFlow.leave(mb, info, Cache.settings(tenant))
        s = Trail.add(s, %{type: "voicemail", number: a.ext_number})
        flow(apps, %{s | vm: vm, action: a})
    end
  end

  # *97: the calling phone's own mailbox, behind its PIN. Without one: "This feature is not
  # available" (refused, phones showed "404 Not Found" and said nothing).
  def run(%{op: :voicemail_menu} = a, s) do
    case s.caller_ext && mailbox(s.tenant_id, s.caller_ext.id) do
      nil ->
        say("file_string://ivr/ivr-this_feature.wav!voicemail/vm-not_available.wav", s)

      mb ->
        {apps, vm} = VoicemailFlow.menu(mb, Cache.settings(s.tenant_id))
        s = Trail.add(s, %{type: "feature", number: s.call.destination})
        flow(apps, %{s | vm: vm, action: a})
    end
  end

  # An IVR menu: plays, collects keys, then routes (ivr_next/2).
  def run(%{op: :fax} = a, s) do
    {apps, fax} = FaxCall.start(a, s)
    s = Trail.add(s, %{type: "fax", id: a.box_id})
    flow(apps, %{s | fax: fax, action: a})
  end

  # A mixed extension: listens for a fax tone first (QPBX.Telephony.Call.FaxCall).
  def run(%{op: :fax_detect} = a, s),
    do: flow(FaxCall.detect(ring_tone(s)), %{s | detect: a, action: a})

  def run(%{op: :conference} = a, s) do
    {apps, conf} = ConferenceFlow.start(a.room, Cache.settings(s.tenant_id))
    s = Trail.add(s, %{type: "conference", id: a.room.id, name: a.room.name})
    flow(member_name(s) ++ Rooms.place(apps, a.room, s.call.media), %{s | conf: conf, action: a})
  end

  # One way to desk phones: nothing to follow, the call ends with the page.
  def run(%{op: :page, legs: legs}, s) do
    for {app, arg} <-
          Paging.apps(legs, s.call.uuid, s.tenant_id, s.call.caller, Cache.settings(s.tenant_id)),
        do: Connection.execute(s.call.uuid, app, arg, Ecto.UUID.generate(), lock: true)

    Trail.add(%{s | action: nil}, %{
      type: "page",
      numbers: legs |> Enum.flat_map(&Trail.callees/1) |> Enum.uniq()
    })
  end

  # Wake-up calls (#52): the call itself, or *68.
  def run(%{op: op} = a, s) when op in [:wakeup, :wakeup_set],
    do: QPBX.Telephony.WakeupFlow.run(a, s)

  # A dial rule's PIN before the call goes out (#88).
  def run(%{op: :dial_pin} = a, s), do: QPBX.Telephony.DialPinFlow.run(a, s)

  # A supervisor listening, whispering or joining (#51).
  def run(%{op: :listen} = a, s), do: QPBX.Telephony.Listen.run(a, s)

  def run(%{op: :queue, queue: q} = a, s),
    do: QPBX.Telephony.QueueFlow.start(a, Trail.add(s, %{type: "queue", id: q.id, name: q.name}))

  # An announcement: answered, its recording, then its next step (Channel, on completion). A
  # removed recording is skipped. Keys end it only when it is skippable (FreeSWITCH's default
  # terminator is *).
  def run(%{op: :announcement, announcement: ann} = a, s) do
    s = Trail.add(s, %{type: "announcement", id: ann.id, name: ann.name})

    case Prompts.play_file(s.tenant_id, ann.prompt_id) do
      nil ->
        run(a.next, s)

      path ->
        keys = if ann.skippable, do: "0123456789*#", else: "none"

        flow(
          Answer.apps() ++
            [
              {"set", "playback_terminators=#{keys}"},
              {"set", "transfer_ringback=#{ring_tone(s)}"},
              {"playback", path}
            ],
          %{s | played: a.next, action: a}
        )
    end
  end

  # An AI voice agent (#68).
  def run(%{op: :voice_agent} = a, s), do: VoiceAgents.run(a, s)

  def run(%{op: :ivr} = a, s) do
    {apps, ivr} = IvrFlow.start(a, s.tenant_id, Cache.settings(s.tenant_id))
    s = Trail.add(s, %{type: "ivr", id: a.ivr.id, name: a.ivr.name})
    flow(apps, %{s | ivr: ivr, action: a})
  end

  def run(%{op: op} = a, s)
      when op in [:toggle_time_condition, :feature, :agent],
      do: Features.run_feature(a, Trail.add(s, %{type: "feature", number: s.call.destination}))

  def run(%{op: op} = a, s) when op in [:pickup, :park, :retrieve],
    do: Features.run_feature(a, s)

  # A dial to a carrier passes call admission first (once per destination number).
  def run(%{op: :dial, trunk_call: %{} = meta} = action, s) do
    # A call to a carrier is outbound in its CDR, also when admission refuses it.
    Connection.execute(s.call.uuid, "set", "qpbx_direction=outbound", Ecto.UUID.generate())

    case admit_outbound(meta, s) do
      {:ok, left, s} ->
        action
        |> limit_duration(left)
        |> announce(meta, s)
        |> EmergencyLocation.put(meta, s)
        |> dial(s)

      {:reject, cause, s} ->
        run(%{op: :reject, cause: cause}, s)
    end
  end

  def run(%{op: :dial} = action, s), do: dial(action, s)

  # The calling extension's announcement (#29): FreeSWITCH plays it to the answering party and
  # bridges when it ends (`group_confirm_key=exec`), at most `announce_max_seconds` of it; the caller
  # hears ringing until then.
  defp announce(action, %{announce: id, tenant_id: tid}, s) when is_binary(id) do
    case Prompts.play_file(tid, id) do
      nil ->
        action

      path ->
        # The called party hanging up during it fails the dial: the caller is refused from its
        # cause (busy, 486), not from that party's BYE (FreeSWITCH would send 500).
        Connection.execute(
          s.call.uuid,
          "set",
          "sip_ignore_remote_cause=true",
          Ecto.UUID.generate()
        )

        dial =
          action.dial
          |> Helpers.put_global("playback_timeout_as_success=true")
          |> Helpers.put_global(
            "playback_timeout_sec=#{Cache.settings(tid).announce_max_seconds}"
          )
          # A second of silence first: a mobile's audio often opens a moment after it answers.
          |> Helpers.put_global(
            "group_confirm_file='playback file_string://silence_stream://1000!#{path}'"
          )
          |> Helpers.put_global("group_confirm_key=exec")

        %{action | dial: dial}
    end
  end

  defp announce(action, _meta, _s), do: action

  # A message as early media (not answered: no call record as answered, no charge to an outside
  # caller), then the call is refused with `cause`.
  defp say_unanswered(prompt, cause, s, rule \\ nil) do
    # sleep and playback are paced by the caller's audio: a phone that sends none would hold
    # the call; it ends after 20 seconds whatever happens.
    # The caller gets this cause, not the failed dial's SIP code (a phone's dead connection
    # would reach it as 477 "send failed").
    for {app, arg} <- [
          {"set", "sip_ignore_remote_cause=true"},
          {"sched_hangup", "+20 #{cause}"},
          {"pre_answer", ""},
          {"sleep", "500"},
          {"playback", Voice.prompt(prompt, language(s))},
          {"hangup", cause}
        ],
        do: Connection.execute(s.call.uuid, app, arg, Ecto.UUID.generate(), lock: true)

    Trail.add(%{s | action: nil}, %{type: "refused", cause: cause, name: rule})
  end

  @doc "Answers, says one prompt (a feature code's result) and hangs up."
  def say(prompt, s) do
    apps =
      [{"sched_hangup", "+20 NORMAL_CLEARING"}] ++
        Answer.apps() ++
        [{"playback", Voice.prompt(prompt, language(s))}, {"hangup", "NORMAL_CLEARING"}]

    for {app, arg} <- apps,
        do: Connection.execute(s.call.uuid, app, arg, Ecto.UUID.generate(), lock: true)

    %{s | action: nil}
  end

  defp language(s), do: s.tenant_id |> safe_tenant() |> Voice.language()

  defp mailbox(nil, _ext_id), do: nil

  defp mailbox(tid, ext_id) do
    Voicemail.mailbox_system(tid, ext_id)
  rescue
    e ->
      Logger.error("voicemail: mailbox lookup failed: #{Exception.message(e)}")
      nil
  end

  # A room names its members by the channel's own caller ID: a phone's is its device login, so
  # it takes its extension's number and name.
  defp member_name(%{caller_ext: %{number: number} = ext}),
    do: [
      {"set_profile_var", "caller_id_number=#{fs_text(number)}"},
      {"set_profile_var", "caller_id_name=#{fs_text(ext[:name] || number)}"}
    ]

  defp member_name(_s), do: []

  @doc """
  Sends the flow's applications in order, in the company's language (`QPBX.Telephony.Voice`); the last one's completion is the next step. Each with
  the event lock: without it FreeSWITCH starts the next one inside the running one (the greeting,
  the tone and the recording all at once, the greeting never heard).
  """
  def flow([], s), do: s

  def flow(apps, s) do
    uuid = s.call.uuid

    id =
      apps
      |> Voice.apps(language(s))
      |> Enum.reduce(nil, fn {app, arg}, _ ->
        id = Ecto.UUID.generate()
        Connection.execute(uuid, app, arg, id, lock: true)
        id
      end)

    %{s | pending: id}
  end

  @doc "Dials (after waking a push app, if any), its phones as they are registered now."
  def dial(%{op: :dial} = action, s) do
    action = %{action | dial: Router.refresh_device_legs(action.dial)}
    s = Trail.ringing(s, action)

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

    case Connection.execute(uuid, "bridge", VoiceAgents.login(action) <> action.dial, id) do
      {:ok, _} ->
        Events.dialing(%{s | action: action, pending: id})

      {:error, reason} ->
        Logger.error("call #{uuid}: bridge not started: #{inspect(reason)}")
        run(action.failed, s)
    end
  end

  @doc "The next step after a dial ended with `outcome`."
  def after_dial(outcome, action, s)

  # A push extension's dial: it may wait for the woken phone and dial again.
  def after_dial(outcome, action, %{push: %{}} = s) do
    case PushWake.after_dial(outcome, s) do
      {:go_on, s} -> after_dial(outcome, action, s)
      {:redial, s} -> dial(action, s)
      {:wait, s} -> %{s | action: action}
    end
  end

  def after_dial(:answered, _action, s) do
    # The call happened; when the bridge ends, so does the call.
    Connection.hangup(s.call.uuid, "NORMAL_CLEARING")
    s
  end

  def after_dial(:cancelled, _action, s), do: Trail.result(s, :cancelled)

  def after_dial(outcome, action, s) do
    # Not answered there: that extension's lamp goes off before the next step.
    s =
      if action[:ext_number],
        do: lamp(s, action.ext_number, action.domain, s.call.caller, "recipient", "terminated"),
        else: s

    run(Map.fetch!(action, outcome), Trail.result(s, outcome))
  end

  @doc "An announcement ended: keys go back to FreeSWITCH's default (hold music), then `next`."
  def announced(next, s) do
    Connection.execute(s.call.uuid, "unset", "playback_terminators", Ecto.UUID.generate())
    run(next, s)
  end

  @doc "The IVR's next step after its applications completed."
  def ivr_next(e, %{ivr: ivr, action: a} = s) do
    tenant = Cache.tenant(s.tenant_id)
    next = IvrFlow.next(e, ivr, tenant)
    s = key_pressed(s, e, next)

    case next do
      {:apps, apps, ivr} ->
        flow(apps, %{s | ivr: ivr})

      {:route, dest, hops} ->
        IvrFlow.cleanup(ivr)
        s = hold_music(s)
        tone = if ivr.ivr.connect_with == "music" && s.hold, do: s.hold, else: ring_tone(s)
        Connection.execute(s.call.uuid, "set", "transfer_ringback=#{tone}", Ecto.UUID.generate())
        ctx = Map.put(base_ctx(), :tenant, tenant)
        run(Destinations.route(dest, a.caller, ctx, hops, a.shown), %{s | ivr: nil})
    end
  rescue
    err ->
      Logger.error("call #{s.call.uuid}: IVR failed: #{Exception.message(err)}")
      run(%{op: :reject, cause: "NORMAL_TEMPORARY_FAILURE"}, %{s | ivr: nil})
  end

  # A key, or none, follows each collection (not the menu's goodbye). A route with hops left over
  # is the menu's own: nothing, or nothing right, was pressed.
  defp key_pressed(s, %{"Application" => "play_and_get_digits"} = e, next) do
    result = if match?({:route, _dest, 0}, next), do: "ok", else: "invalid"
    key = IvrFlow.pressed(e, s.ivr)

    s
    |> Trail.add(%{type: "ivr_key", key: key, result: result})
    |> Reach.key(key, result == "ok")
    |> Reach.opt_out(key)
  end

  defp key_pressed(s, _e, _next), do: s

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

  @doc "Callers on hold hear the tenant's hold music (both legs: either side may hold)."
  def hold_music(%{hold: nil, tenant_id: tid} = s) when is_binary(tid) do
    case Prompts.hold_file(tid) do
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

  def hold_music(s), do: s

  @doc """
  Callers on hold hear prompt `id` of the tenant (a number's or a queue's music), over whatever
  was chosen before; a removed one leaves the company's.
  """
  def hold_music(s, nil), do: hold_music(s)

  def hold_music(%{tenant_id: tid} = s, id) do
    case Prompts.play_file(tid, id) do
      nil ->
        hold_music(s)

      path ->
        Connection.execute(s.call.uuid, "export", "hold_music=#{path}", Ecto.UUID.generate())
        %{s | hold: path}
    end
  rescue
    e ->
      Logger.error("call #{s.call.uuid}: hold music lookup failed: #{Exception.message(e)}")
      hold_music(s)
  end
end
