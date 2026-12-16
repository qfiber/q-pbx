defmodule QPBX.Events.ReachEvent do
  @moduledoc """
  A step of a call the system placed for a company (`QPBX.Reach`, #43). `type` is the webhook's
  name without the `reach.` prefix: `placed` (rings), `answered`, `key` (`key`: `%{ivr_id, menu,
  key, valid}`, pressed in a menu), `connected` (put through to `target`, as in `CallEvent`) and
  `ended` (`outcome` answered, no_answer, busy, failed, opted_out,
  refused or cancelled; `reason`; `keys`, all pressed
  in order). `external_id` is the company's own reference; `call_id` the call in the call records
  and `call.*` events, once answered; `test`: one the company placed to try its menu (#45). Version 1.
  """
  @types ~w(placed answered key connected ended)

  @enforce_keys [:type, :tenant_id, :reach_call_id, :at]
  defstruct version: 1,
            # Filled by QPBX.Events.publish/1: the same for every webhook and stream message.
            id: nil,
            type: nil,
            tenant_id: nil,
            reach_call_id: nil,
            external_id: nil,
            call_id: nil,
            number: nil,
            from_number: nil,
            ivr_id: nil,
            key: nil,
            target: nil,
            outcome: nil,
            reason: nil,
            keys: [],
            test: false,
            at: nil

  def types, do: @types
  def topic, do: "reach"
end
