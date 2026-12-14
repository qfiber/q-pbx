defmodule QPBX.Events.AgentChangeEvent do
  @moduledoc """
  A change an AI agent asked for that waits for a person (`QPBX.Core.AgentChanges`, #66).
  `type`: `proposed`, then `applied`, `failed` (approved, but the request was refused) or
  `rejected`. `summary` is the change in plain words. Version 1.
  """
  @types ~w(proposed applied failed rejected)

  @enforce_keys [:type, :tenant_id, :change_id, :at]
  defstruct version: 1,
            id: nil,
            type: nil,
            tenant_id: nil,
            change_id: nil,
            tool: nil,
            summary: nil,
            api_key_name: nil,
            decided_by: nil,
            at: nil

  def types, do: @types
  def topic, do: "agent_changes"
end
