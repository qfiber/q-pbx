defmodule QPBX.Telephony.WakeupFlow do
  @moduledoc """
  The two calls of a wake-up (#52), run by the call process (`Call.Steps.run/2`, then each
  finished application through `next/2`):

    * the wake-up call itself (`%{op: :wakeup, id}`, placed by `Wakeups.Scheduler`): the
      message, up to three times, asking for 1 (confirmed: thanks, goodbye) or 5 (snoozed: "we
      will call you again in" the company's `wakeup_snooze_minutes`); anything else is a missed try. The result goes to `Wakeups.result/2`.
    * `*68` from a phone (`%{op: :wakeup_set, digits}`): the time asked (HHMM, the company's
      time zone; `0` cancels), or taken from the digits dialled after the code; said back.
      Setting it again changes it and keeps whether it repeats daily.
  """
  alias QPBX.Core.Scope
  alias QPBX.Telephony.{Answer, Cache, Wakeups}
  alias QPBX.Telephony.Call.{Steps, Trail}

  @enter_time "ivr/ivr-wakeup_enter_time.wav"
  @message "ivr/ivr-wakeup_message.wav"
  @goodbye {"playback", "voicemail/vm-goodbye.wav"}
  @hangup {"hangup", "NORMAL_CLEARING"}

  @doc "Starts either call; returns the call state."
  def run(%{op: :wakeup, id: id} = a, s) do
    Wakeups.answered(id)

    key = Answer.collect("1 1 3 6000 #", @message, "qpbx_wakeup_key", "[15]")
    s = Trail.add(%{s | action: a, wakeup: %{step: :wake, id: id}}, %{type: "wakeup"})
    Steps.flow([{"sleep", "1000"}, key], s)
  end

  def run(%{op: :wakeup_set, digits: ""} = a, %{caller_ext: %{}} = s) do
    ask = Answer.collect("1 4 3 8000 #", @enter_time, "qpbx_wakeup_time", "^(0|\\d{4})$")
    Steps.flow(Answer.apps() ++ [ask], %{s | action: a, wakeup: %{step: :ask}})
  end

  def run(%{op: :wakeup_set, digits: digits} = a, %{caller_ext: %{}} = s),
    do:
      Steps.flow(Answer.apps() ++ apply_digits(digits, s), %{
        s
        | action: a,
          wakeup: %{step: :done}
      })

  def run(%{op: :wakeup_set}, s), do: Steps.run(%{op: :reject, cause: "CALL_REJECTED"}, s)

  @doc "The last application finished: the next ones, and the new state."
  def next(e, %{wakeup: %{step: :wake, id: id}} = s) do
    {outcome, apps} =
      case e["variable_qpbx_wakeup_key"] do
        "1" -> {:confirmed, [{"playback", "ivr/ivr-thank_you.wav"}, @goodbye]}
        "5" -> {:snoozed, [{:again_in, Cache.settings(s.tenant_id).wakeup_snooze_minutes}]}
        _ -> {:missed, [@goodbye]}
      end

    Wakeups.result(id, outcome)
    s = Trail.add(s, %{type: "wakeup_result", result: Atom.to_string(outcome)})
    Steps.flow(apps ++ [@hangup], %{s | wakeup: %{step: :done}})
  end

  def next(e, %{wakeup: %{step: :ask}} = s),
    do:
      Steps.flow(apply_digits(e["variable_qpbx_wakeup_time"] || "", s), %{
        s
        | wakeup: %{step: :done}
      })

  def next(_e, s), do: s

  # What the phone asked for, done and said back.
  defp apply_digits(digits, s) do
    scope = %Scope{kind: :tenant, tenant_id: s.tenant_id}
    who = {:system, "phone #{s.caller_ext.number} (wake-up call)"}
    own = Wakeups.of_extension(s.tenant_id, s.caller_ext.id)

    said =
      case parse(digits) do
        :cancel when own != nil ->
          Wakeups.cancel(scope, own.id, who)
          [{"playback", "ivr/ivr-wakeup_cancelled.wav"}]

        :cancel ->
          [{"playback", "ivr/ivr-wakeup_cancelled.wav"}]

        {:ok, at} ->
          {:ok, _} =
            Wakeups.set(scope, s.caller_ext.id, %{at: at, daily: own != nil and own.daily}, who)

          [{"playback", "ivr/ivr-wakeup_set_for.wav"}, {:clock, at.hour, at.minute}]

        :error ->
          [{"playback", "ivr/ivr-that_was_an_invalid_entry.wav"}]
      end

    said ++ [@goodbye, @hangup]
  end

  @doc "Digits typed for a wake-up: `0` cancels, HHMM a time (00:00 to 23:59)."
  def parse("0"), do: :cancel

  def parse(<<h::binary-size(2), m::binary-size(2)>>) do
    with {h, ""} <- Integer.parse(h),
         {m, ""} <- Integer.parse(m),
         {:ok, t} <- Time.new(h, m, 0),
         do: {:ok, t},
         else: (_ -> :error)
  end

  def parse(_), do: :error
end
