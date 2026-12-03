defmodule QPBX.Events.CallRecorded do
  @moduledoc """
  A call's record was stored (its a-leg, once, when the CDR importer saves it): who called whom,
  when, how long, how it ended. Feeds the call records sent to syslog (`QPBX.Integrations.Syslog`).
  Version 1.
  """
  @enforce_keys [:tenant_id, :call_id, :started_at]
  defstruct version: 1,
            id: nil,
            tenant_id: nil,
            call_id: nil,
            direction: nil,
            caller_number: nil,
            caller_name: nil,
            destination: nil,
            trunk_id: nil,
            started_at: nil,
            answered_at: nil,
            ended_at: nil,
            duration: 0,
            billsec: 0,
            disposition: nil,
            hangup_cause: nil,
            note: nil

  def topic, do: "call_records"
end
