defmodule QPBX.Telephony.Call.Steps.Dial do
  @moduledoc """
  Dialling, for `QPBX.Telephony.Call.Steps`: call admission for a carrier, the calling
  extension's announcement to whoever answers (#29), the bridge (after waking a push app) and
  the next step when a dial ends.
  """
  require Logger

  alias QPBX.Telephony.{Cache, Prompts, PushWake, Router, VoiceAgents}
  alias QPBX.Telephony.Call.{Emergency, EmergencyLocation, Events, Recorder, Steps, Trail}
  alias QPBX.Telephony.Call.Steps.Say
  alias QPBX.Telephony.ESL.Connection
  alias QPBX.Telephony.Router.Helpers
  import QPBX.Telephony.Call.Lamps, only: [lamp: 6]
  import QPBX.Telephony.Call.Limits, only: [admit_outbound: 2, limit_duration: 2]

  @doc "A dial to a carrier: call admission first (once per destination number), then the dial."
  def carrier(%{trunk_call: %{} = meta} = action, s) do
    admitted = admit_outbound(meta, s)

    # A call to a carrier is outbound in its CDR, also when admission refuses it.
    unless match?({{:reject, _, _}, %{refused: _}}, {admitted, action}),
      do: Connection.execute(s.call.uuid, "set", "qpbx_direction=outbound", Ecto.UUID.generate())

    case admitted do
      {:ok, left, s} ->
        {action, s} = action |> limit_duration(left) |> announce(meta, s)
        action |> EmergencyLocation.put(meta, s) |> dial(s)

      # A ring group, follow-me or forward goes on without its outside numbers.
      {:reject, cause, s} ->
        Steps.run(action[:refused] || %{op: :reject, cause: cause}, s)
    end
  end

  # The calling extension's announcement (#29): FreeSWITCH plays it to the answering party and
  # bridges when it ends (`group_confirm_key=exec`), at most `announce_max_seconds` of it; the caller
  # hears ringing until then. A call an extension forwards, or its follow-me, plays that
  # extension's only when the call is recorded (#99); a recorded one records it too.
  defp announce(action, meta, s) do
    recorded? = Recorder.recorded?(s, action)

    case meta[:announce] || (recorded? && meta[:notice]) do
      id when is_binary(id) -> announce(action, meta, id, recorded?, s)
      _ -> {action, s}
    end
  end

  defp announce(action, meta, id, recorded?, s) do
    case Prompts.play_file(s.tenant_id, id) do
      nil ->
        {action, s}

      path ->
        # The called party hanging up during it fails the dial: the caller is refused from its
        # cause (busy, 486), not from that party's BYE (FreeSWITCH would send 500).
        Connection.execute(
          s.call.uuid,
          "set",
          "sip_ignore_remote_cause=true",
          Ecto.UUID.generate()
        )

        {dial, s} = announced_legs(action.dial, path, recorded?, s)
        # The ring time counts for each leg: one that answered late still hears all of it.
        dial = Helpers.put_global(dial, "leg_timeout=#{action.timeout}")
        timeout = action.timeout + message_seconds(s) + 1
        {%{action | dial: dial, timeout: timeout, trunk_call: Map.put(meta, :announce, id)}, s}
    end
  end

  # On the outside legs only: a phone rung with them (follow-me) is connected at once.
  defp announced_legs(dial, path, recorded?, s) do
    # A second of silence first: a mobile's audio often opens a moment after it answers.
    message =
      ",playback_timeout_as_success=true" <>
        ",playback_timeout_sec=#{Cache.settings(s.tenant_id).announce_max_seconds}" <>
        ",group_confirm_timeout=#{message_seconds(s)}" <>
        ",group_confirm_file='playback file_string://silence_stream://1000!#{path}'" <>
        ",group_confirm_key=exec"

    [first | rest] = String.split(dial, ",qpbx_class=")

    Enum.reduce(rest, {first, s}, fn leg, {dial, s} ->
      {record, s} = if recorded?, do: Recorder.answered_leg(s), else: {"", s}
      {dial <> message <> record <> ",qpbx_class=" <> leg, s}
    end)
  end

  # The silence and the longest message, and a little more.
  defp message_seconds(s), do: Cache.settings(s.tenant_id).announce_max_seconds + 3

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
    s = s |> Say.hold_music() |> Emergency.callback(action) |> Recorder.prepare(action)
    Connection.execute(uuid, "set", "call_timeout=#{action.timeout}", Ecto.UUID.generate())
    music_while_ringing(action, s)

    case Connection.execute(uuid, "bridge", VoiceAgents.login(action) <> action.dial, id) do
      {:ok, _} ->
        Events.dialing(%{s | action: action, pending: id})

      {:error, reason} ->
        Logger.error("call #{uuid}: bridge not started: #{inspect(reason)}")
        Steps.run(action.failed, s)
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

    Steps.run(Map.fetch!(action, outcome), Trail.result(s, outcome))
  end

  @doc "An announcement ended: keys go back to FreeSWITCH's default (hold music), then `next`."
  def announced(next, s) do
    s = Recorder.announcement_ended(s)
    Connection.execute(s.call.uuid, "unset", "playback_terminators", Ecto.UUID.generate())
    Steps.run(next, s)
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
end
