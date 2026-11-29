defmodule QPBX.Core.ParkingLot do
  @moduledoc """
  A tenant's call parking (`QPBX.Core.Parking`): transfer a call to `number` (the first free
  slot) or to a slot (`first_slot` .. `first_slot + slots - 1`); dial a slot to take the call
  back. Unclaimed after `timeout_seconds`, it rings whoever parked it. Until a tenant saves
  its own, the defaults apply (70, slots 71 to 78, 45 seconds), as in FreePBX.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "parking_lots" do
    field :tenant_id, :binary_id
    field :enabled, :boolean, default: true
    field :number, :string, default: "70"
    field :first_slot, :integer, default: 71
    field :slots, :integer, default: 8
    field :timeout_seconds, :integer, default: 45
    timestamps(type: :utc_datetime)
  end

  def changeset(lot, attrs) do
    lot
    |> cast(attrs, [:enabled, :number, :first_slot, :slots, :timeout_seconds])
    |> validate_required([:number, :first_slot, :slots, :timeout_seconds])
    |> validate_format(:number, ~r/\A[1-9]\d{1,5}\z/,
      message: "must be 2 to 6 digits, not starting with 0"
    )
    |> validate_number(:first_slot, greater_than_or_equal_to: 10, less_than_or_equal_to: 999_990)
    |> validate_number(:slots, greater_than_or_equal_to: 1, less_than_or_equal_to: 50)
    |> validate_number(:timeout_seconds, greater_than_or_equal_to: 10, less_than_or_equal_to: 600)
    |> then(fn cs ->
      if get_field(cs, :number) in slot_numbers(apply_changes(cs)),
        do: add_error(cs, :number, "is one of the slots"),
        else: cs
    end)
  end

  @doc "The slot numbers, as dialled."
  def slot_numbers(%{first_slot: f, slots: n}) when is_integer(f) and is_integer(n),
    do: for(i <- 0..(n - 1), do: Integer.to_string(f + i))

  def slot_numbers(_), do: []

  @doc "Every number the lot uses: its own and its slots."
  def numbers(lot), do: [lot.number | slot_numbers(lot)]
end
