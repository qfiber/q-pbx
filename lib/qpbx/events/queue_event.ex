defmodule QPBX.Events.QueueEvent do
  @moduledoc """
  A caller in a call queue (`QPBX.Telephony.QueueFlow`). `type` is the webhook's name without
  the `queue.` prefix: `joined` (the caller starts waiting), `answered` (an agent took it:
  `agent_extension_id`), `abandoned` (the caller hung up while waiting), `overflow` (waited the
  queue's longest wait and went to its overflow destination). `waited_seconds` from joining
  (0 on `joined`). Version 1.
  """
  @types ~w(joined answered abandoned overflow)

  @enforce_keys [:type, :tenant_id, :queue_id, :call_id, :at]
  defstruct version: 1,
            # Filled by QPBX.Events.publish/1: the same for every webhook and stream message.
            id: nil,
            type: nil,
            tenant_id: nil,
            queue_id: nil,
            queue_name: nil,
            call_id: nil,
            caller: nil,
            agent_extension_id: nil,
            waited_seconds: 0,
            at: nil

  def types, do: @types
  def topic, do: "queues"
end
