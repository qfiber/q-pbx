defmodule QPBX.Directory.CallShare do
  @moduledoc "On the directory: a cell's share of a reseller's calls at once (`QPBX.Directory.CallShares`)."
  use Ecto.Schema

  @primary_key false
  schema "directory_call_shares" do
    field :reseller_id, :binary_id, primary_key: true
    field :cell_id, :binary_id, primary_key: true
    # The most the cell may believe it has: never less than it does.
    field :share, :integer, default: 0
    # Of the last raise.
    field :grant, :integer, default: 0
    # Calls in progress, as the cell said last.
    field :used, :integer, default: 0
    # It needs more (`Sharing.near?/1`).
    field :asking, :boolean, default: false
    field :raised_at, :utc_datetime_usec
    field :heard_at, :utc_datetime_usec
    # New here and told nothing since (`Sharing.grant/5`).
    field :waiting_at, :utc_datetime_usec
  end
end
