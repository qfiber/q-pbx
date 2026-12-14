defmodule QPBX.Core.AgentChange do
  @moduledoc """
  A change an AI agent asked for through the MCP server that waits for a company admin: the
  `/v1` request it would make (`method`, `path`, `body`) and a summary in plain words.
  """
  use Ecto.Schema

  @states ~w(pending applied failed rejected)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "agent_changes" do
    field :tenant_id, :binary_id
    field :api_key_id, :binary_id
    field :api_key_name, :string
    field :tool, :string
    field :method, :string
    field :path, :string
    field :body, :map, default: %{}
    field :summary, :string
    field :state, :string, default: "pending"
    field :result, :map
    field :decided_by_id, :binary_id
    field :decided_by_name, :string
    field :decided_at, :utc_datetime
    field :expires_at, :utc_datetime
    timestamps(type: :utc_datetime, updated_at: false)
  end

  def states, do: @states

  @doc "The state as people see it: a pending change past its time is expired."
  def state(%__MODULE__{state: "pending", expires_at: at}) do
    if DateTime.compare(at, DateTime.utc_now()) == :gt, do: "pending", else: "expired"
  end

  def state(%__MODULE__{state: s}), do: s
end
