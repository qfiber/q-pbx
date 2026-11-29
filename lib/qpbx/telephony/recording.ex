defmodule QPBX.Telephony.Recording do
  @moduledoc "A call's recording (`QPBX.Telephony.Recordings`): the file in storage and the call."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "recordings" do
    field :tenant_id, :binary_id
    field :call_id, :binary_id
    field :file_key, :string, redact: true
    field :format, :string
    field :size, :integer
    field :duration, :integer, default: 0
    field :direction, :string
    field :from, :string
    field :to, :string
    field :extension_ids, {:array, :binary_id}, default: []
    field :started_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end
end
