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
    Rooms,
    VoiceAgents,
    Voicemail,
    VoicemailFlow
  }

  alias QPBX.Telephony.Call.{FaxCall, Features, Reach, Recorder, Trail}
  alias QPBX.Telephony.Call.Steps.{Dial, Say}
  alias QPBX.Telephony.ESL.Connection
  import QPBX.Telephony.Call.Limits, only: [safe_tenant: 1]
  import QPBX.Telephony.Call.Routing, only: [base_ctx: 0]
  import QPBX.Telephony.Router.Helpers, only: [fs_text: 1]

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

    Say.say_unanswered(prompt, cause, s, rule && (rule.name || rule.pattern))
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
        Say.say_unanswered("voicemail/vm-not_available_no_voicemail.wav", a.otherwise.cause, s)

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
        {record, s} = Recorder.announcement(s)

        flow(
          Answer.apps() ++
            [
              {"set", "playback_terminators=#{keys}"},
              {"set", "transfer_ringback=#{ring_tone(s)}"}
            ] ++ record ++ [{"playback", path}],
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

  def run(%{op: :dial, trunk_call: %{}} = action, s), do: Dial.carrier(action, s)
  def run(%{op: :dial} = action, s), do: dial(action, s)

  ## Dialling (Steps.Dial) and what the caller hears (Steps.Say)

  @doc "Dials (after waking a push app, if any), its phones as they are registered now."
  defdelegate dial(action, s), to: Dial
  @doc "The next step after a dial ended with `outcome`."
  defdelegate after_dial(outcome, action, s), to: Dial
  @doc "An announcement ended: keys go back to FreeSWITCH's default (hold music), then `next`."
  defdelegate announced(next, s), to: Dial

  @doc "Sends a flow's applications in order, in the company's language; the last one's completion is the next step."
  defdelegate flow(apps, s), to: Say
  @doc "Answers, says one prompt (a feature code's result) and hangs up."
  defdelegate say(prompt, s), to: Say
  @doc "Callers on hold hear the tenant's hold music."
  defdelegate hold_music(s), to: Say
  @doc "Callers on hold hear prompt `id` of the tenant, over whatever was chosen before."
  defdelegate hold_music(s, id), to: Say
  @doc "What an answered call hears while the next phone rings: its company's ring tone."
  defdelegate ring_tone(s), to: Say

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
end
