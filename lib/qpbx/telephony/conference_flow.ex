defmodule QPBX.Telephony.ConferenceFlow do
  @moduledoc """
  A caller joining a conference room (`QPBX.Core.Conference`), driven by the call process like
  `VoicemailFlow`. A room with a PIN asks for it (three tries, the company's setting, then goodbye): the moderator PIN
  joins as moderator, the participants' PIN (or nothing, pressing # or waiting, when the room has
  only a moderator PIN) as a participant. A room without PINs joins at once. Participants of a
  room that waits for its moderator hear a notice until one joins (FreeSWITCH's `wait-mod`).
  Every room is `qpbx-<room id>` in the `qpbx` profile (`conference.conf`). Pure steps: each
  returns the applications to run in order and the new state.
  """
  alias QPBX.Core.{CallSettings, Pin}
  alias QPBX.Telephony.Answer

  @doc "The applications to start with and the flow's state."
  def start(room, settings \\ %CallSettings{}) do
    if room.pin_hash || room.moderator_pin_hash,
      do:
        {Answer.apps() ++ [prompt(1)],
         %{room: room, tries: settings.conference_pin_tries, step: {:pin, 1}}},
      else: join(%{room: room}, :participant)
  end

  @doc "The last application finished; returns `{apps, state}` (apps empty: nothing more to do)."
  def next(e, %{step: {:pin, n}} = c) do
    typed = e["variable_qpbx_conf_pin#{n}"] || ""

    cond do
      (typed != "" and c.room.moderator_pin_hash) && Pin.ok?(c.room.moderator_pin_hash, typed) ->
        join(c, :moderator)

      participant?(c.room, typed) ->
        join(c, :participant)

      n < c.tries ->
        {[{"playback", "conference/conf-bad-pin.wav"}, prompt(n + 1)], %{c | step: {:pin, n + 1}}}

      true ->
        {[{"playback", "conference/conf-bad-pin.wav"}, {"hangup", "NORMAL_CLEARING"}],
         %{c | step: :done}}
    end
  end

  # The caller left the room (or was removed from it): the call ends.
  def next(_e, %{step: :joined} = c), do: {[{"hangup", "NORMAL_CLEARING"}], %{c | step: :done}}
  def next(_e, c), do: {[], c}

  @doc "The FreeSWITCH conference name of a room."
  def name(room), do: "qpbx-#{room.id}"

  defp participant?(%{pin_hash: nil}, ""), do: true
  defp participant?(%{pin_hash: nil}, _typed), do: false
  defp participant?(%{pin_hash: hash}, typed), do: typed != "" and Pin.ok?(hash, typed)

  defp join(c, role) do
    flags =
      case role do
        :moderator -> "+flags{moderator}"
        :participant when c.room.wait_for_moderator -> "+flags{wait-mod}"
        :participant -> ""
      end

    answer = if Map.has_key?(c, :step), do: [], else: Answer.apps()
    {answer ++ [{"conference", "#{name(c.room)}@qpbx#{flags}"}], Map.put(c, :step, :joined)}
  end

  # One try per prompt (our own count): with only a moderator PIN, a participant who types
  # nothing joins after the timeout.
  defp prompt(n),
    do:
      Answer.collect(
        "0 10 1 6000 #",
        "conference/conf-enter_conf_pin.wav",
        "qpbx_conf_pin#{n}",
        "\\d*"
      )
end
