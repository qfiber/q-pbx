defmodule QPBX.Core.UserSession do
  @moduledoc "One signed-in browser. The cookie holds a random token; only its hash is stored."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "user_sessions" do
    field :token_hash, :binary, redact: true
    field :account_type, :string
    field :account_id, :binary_id
    field :tenant_id, :binary_id
    field :ip, :string
    field :user_agent, :string
    # In a cell: the directory's pass it began with; it ends with the session there.
    field :directory_pass_id, :binary_id
    field :last_seen_at, :utc_datetime
    field :expires_at, :utc_datetime
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
