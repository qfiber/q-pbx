defmodule QPBX.Events.AgentStatusChanged do
  @moduledoc """
  A queue agent's status changed, for all its queues (`QPBX.Core.Agents`; webhook
  `agent.status_changed`): `status` is `available`, `paused` (with a `reason`: break, lunch,
  meeting, training, other, or nil) or `logged_out`. Version 1.
  """
  @enforce_keys [:tenant_id, :extension_id, :status, :at]
  defstruct version: 1,
            # Filled by QPBX.Events.publish/1: the same for every webhook and stream message.
            id: nil,
            tenant_id: nil,
            extension_id: nil,
            extension: nil,
            status: nil,
            reason: nil,
            at: nil

  def topic, do: "agents"
end
