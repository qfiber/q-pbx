defmodule QPBX.Telephony.CallPath do
  @moduledoc """
  The path a call took through Q-PBX (`call_paths`): its steps in order, written when the call
  ends (`QPBX.Telephony.Call.Trail`, which lists them) and read with its trace and by the reports.
  Names are kept as they were then.
  """
  use Ecto.Schema

  @primary_key {:call_uuid, :binary_id, autogenerate: false}
  schema "call_paths" do
    field :tenant_id, :binary_id
    field :steps, {:array, :map}
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
