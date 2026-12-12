defmodule QPBX.Telephony.Wakeup do
  @moduledoc "A wake-up call (#52): one per extension, at a local time of day, once or daily."
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "wakeup_calls" do
    field :tenant_id, :binary_id
    field :extension_id, :binary_id
    field :at, :time
    field :daily, :boolean, default: false
    field :next_at, :utc_datetime
    field :tries, :integer, default: 0
    field :calling_at, :utc_datetime
    field :last_result, :string
    field :last_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end

  @doc "The time and whether it repeats, as a company admin or a phone sets them."
  def changeset(w, attrs) do
    w
    |> cast(attrs, [:at, :daily])
    |> validate_required([:at])
    |> update_change(:at, &%{&1 | second: 0, microsecond: {0, 0}})
    |> unique_constraint(:extension_id)
  end
end
