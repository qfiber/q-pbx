defmodule QPBX.Core.RecordingPolicy do
  @moduledoc "When calls are recorded (`QPBX.Core.RecordingPolicies`): for a tenant, an extension or a route."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "recording_policies" do
    field :tenant_id, :binary_id
    field :target_type, :string
    field :target_id, :binary_id
    field :mode, :string
    timestamps(type: :utc_datetime)
  end
end
