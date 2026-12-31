defmodule QPBX.Directory.Move do
  @moduledoc "A company that goes from one cell to another (`QPBX.Directory.Moves`)."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "directory_moves" do
    field :organization_id, :binary_id
    belongs_to :from_cell, QPBX.Directory.Cell
    belongs_to :to_cell, QPBX.Directory.Cell
    # "preparing" or "cancelled".
    field :state, :string, default: "preparing"
    # What the new cell said last: rows and files so far and in all, `prepared_at`, `error`.
    field :said, :map, default: %{}
    timestamps(type: :utc_datetime)
  end
end
