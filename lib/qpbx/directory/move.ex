defmodule QPBX.Directory.Move do
  @moduledoc """
  A company that goes from one cell to another (`QPBX.Directory.Moves`). This row alone says which of the two it is in:

  - `preparing`: in the old one, while the new one fetches it;
  - `moving`: in the old one, a try of the switch (`QPBX.Directory.MoveSwitch`), back to `preparing` when it fails;
  - `moved`: in the new one, for good;
  - `cancelled`: in the old one.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "directory_moves" do
    field :organization_id, :binary_id
    belongs_to :from_cell, QPBX.Directory.Cell
    belongs_to :to_cell, QPBX.Directory.Cell
    field :state, :string, default: "preparing"

    # What the new cell said last: rows and files so far and in all, `prepared_at`, `error`, its `trunks`, what `stands`
    # in the way, its `certificate`, where its names lead (`dns`), once it runs it the `phones` that came.
    # The old one: the `trunks` in use, `phones` set up by hand, `carriers` of its own, how many are `online`; once it
    # is gone the `calls` that still came there.
    field :said, :map, default: %{}
    field :old_said, :map, default: %{}
    # When the switch may begin: nil, not asked for.
    field :begin_at, :utc_datetime
    # Trunks of the old cell to those of the new one.
    field :trunks, :map, default: %{}
    # Of waiting for its calls to end, and then: end them, or give up.
    field :wait_minutes, :integer, default: 10
    field :end_calls, :boolean, default: false
    # The longest it is paused.
    field :pause_minutes, :integer, default: 10
    # Why the last try did not switch it.
    field :problem, :string
    field :try, :integer, default: 0
    # The new cell is up to date; the old one has paused it; it is switched; the new one runs it.
    field :ready_at, :utc_datetime
    field :held_at, :utc_datetime
    field :moved_at, :utc_datetime
    field :arrived_at, :utc_datetime
    # The old cell's copy goes now, not after `move_keep_days`; it is gone.
    field :remove_asked, :boolean, default: false
    field :removed_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end

  @doc "How the switch is to go."
  def changeset(move, attrs) do
    move
    |> cast(attrs, [:begin_at, :trunks, :wait_minutes, :end_calls, :pause_minutes])
    |> validate_required([:wait_minutes, :end_calls, :pause_minutes])
    |> validate_number(:wait_minutes, greater_than_or_equal_to: 0, less_than_or_equal_to: 1_440)
    |> validate_number(:pause_minutes, greater_than_or_equal_to: 1, less_than_or_equal_to: 120)
  end
end
