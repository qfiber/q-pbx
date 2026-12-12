defmodule QPBX.Events.WakeupEvent do
  @moduledoc """
  A wake-up call (`QPBX.Telephony.Wakeups`, #52). `type` is the webhook's name without the
  `wakeup.` prefix: `set` (set or changed), `cancelled`, `calling` (an attempt rings: `try`
  counts from 1), `confirmed` (1 pressed), `snoozed` (5 pressed: again in 10 minutes), `missed`
  (an attempt not answered or not confirmed; tried again in 5 minutes), `failed` (the last
  attempt missed: the front desk is alerted). `wake_time` is the company's local time
  ("07:30"); `next_at` the next attempt (nil: none). Version 1.
  """
  @types ~w(set cancelled calling confirmed snoozed missed failed)

  @enforce_keys [:type, :tenant_id, :wakeup_id, :extension_id, :at]
  defstruct version: 1,
            # Filled by QPBX.Events.publish/1: the same for every webhook and stream message.
            id: nil,
            type: nil,
            tenant_id: nil,
            wakeup_id: nil,
            extension_id: nil,
            extension: nil,
            wake_time: nil,
            daily: false,
            next_at: nil,
            try: 0,
            at: nil

  def types, do: @types
  def topic, do: "wakeups"
end
