defmodule QPBX.Directory.Pass do
  @moduledoc "A one-time pass from a session on the directory into one cell (`QPBX.Directory.Passes`)."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "directory_passes" do
    belongs_to :cell, QPBX.Directory.Cell
    field :token_hash, :binary, redact: true
    field :account_type, :string
    field :account_id, :binary_id
    field :session_id, :binary_id
    # The page it opens there (`QPBX.Web.CellPage`), nil: the first.
    field :page, :string
    field :expires_at, :utc_datetime_usec
    field :used_at, :utc_datetime_usec
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
