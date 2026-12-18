defmodule QPBX.Telephony.DialPinFlow do
  @moduledoc """
  A dial rule's PIN (#88), run by the call process: `%{op: :dial_pin, rule, then}` from the
  router answers the phone and asks for a PIN once; one of the rule's PINs lets the call go on
  to `then` (the dial out), named in the audit log (`dial_rule.pin_used`, who it is for); anything
  else refuses it as the rule's block would (`call.blocked`).
  """
  alias QPBX.Core.{Pin, Tenant}
  alias QPBX.Telephony.{Answer, VoicemailFlow}
  alias QPBX.Telephony.Call.{Steps, Trail}

  @doc "Asks for the PIN; returns the call state."
  def run(%{op: :dial_pin, rule: rule} = a, s) do
    ask =
      Answer.collect(
        "4 10 1 8000 #",
        VoicemailFlow.files(["voicemail/vm-enter_pass.wav", "digits/pound.wav"]),
        "qpbx_dial_pin",
        "\\d+"
      )

    s = Trail.add(%{s | action: a, pin: a}, %{type: "dial_pin", name: rule.name || rule.pattern})
    Steps.flow(Answer.apps() ++ [ask], s)
  end

  @doc "The PIN was typed (or not): the call goes on or is refused."
  def next(e, %{pin: %{rule: rule, then: then}} = s) do
    typed = e["variable_qpbx_dial_pin"] || ""
    s = %{s | pin: nil}

    case typed != "" && Enum.find(rule.pins, &Pin.ok?(&1.hash, typed)) do
      %{name: who} ->
        QPBX.Core.audit(
          {:system, "dial rules"},
          "dial_rule.pin_used",
          %Tenant{id: s.tenant_id},
          %{
            number: s.call.destination,
            from: s.caller_ext && s.caller_ext.number,
            rule: rule.name || rule.pattern,
            rule_id: rule.id,
            pin_of: who
          }
        )

        Steps.run(then, s)

      _ ->
        Steps.run(
          %{
            op: :reject,
            cause: "OUTGOING_CALL_BARRED",
            say: "ivr/ivr-not_have_permission.wav",
            note: "dial rule: wrong PIN for " <> (rule.name || rule.pattern),
            dial_rule: rule
          },
          s
        )
    end
  end
end
