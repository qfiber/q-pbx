defmodule QPBX.Directory.Entry do
  @moduledoc "A name and the cell it is in: of one kind, a value is in one cell only."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  @foreign_key_type :binary_id
  schema "directory_entries" do
    field :kind, :string, primary_key: true
    field :value, :string, primary_key: true
    belongs_to :cell, QPBX.Directory.Cell
    # The organization's id in that cell; nil: the platform's own (a free number, a platform key).
    field :organization_id, :binary_id
    # The cell's own clock at the change behind it (QPBX.Core.Reservations).
    field :ticket, :integer
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
