defmodule QPBX.Moves.Move do
  @moduledoc """
  A cell's part in a move, as its directory says (`QPBX.Moves.Follow`): `out`, the cell with `peer_certificate` (its SHA-256) may
  read the company here; `in`, it is fetched from `peer_address`; `gone`, over, and what came of it is being removed.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: false}
  schema "moves" do
    field :organization_id, :binary_id
    field :role, :string
    field :peer, :string
    field :peer_address, :string
    field :peer_certificate, :string

    # As the directory says (`QPBX.Directory.Move`): "preparing", "moving" or "moved", and the try. `hold`: in the
    # old cell, pause it; in the new one, it is paused.
    field :state, :string, default: "preparing"
    field :try, :integer, default: 0
    field :hold, :boolean, default: false
    field :end_calls, :boolean, default: false
    field :trunks, :map, default: %{}
    # The try for which this cell did its part: brought it up to date; paused it.
    field :ready_try, :integer
    # In the new cell: the try whose last copy is here.
    field :copied_try, :integer
    # In the new cell: it is here.
    field :arrived_at, :utc_datetime
    # In the new cell: the old one's later records until then are here (`QPBX.Moves.Late`).
    field :late_until, :utc_datetime
    # In the old cell: its copy is to go.
    field :remove, :boolean, default: false
    # Of the last or present round in the new cell.
    field :rows_total, :integer, default: 0
    field :rows_done, :integer, default: 0
    field :files_total, :integer, default: 0
    field :files_done, :integer, default: 0
    # Not readable in the old cell either.
    field :files_missing, :integer, default: 0
    # When everything the old cell had was here.
    field :prepared_at, :utc_datetime
    field :error, :string
    timestamps(type: :utc_datetime)
  end
end
