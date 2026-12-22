defmodule QPBX.Core.Passkey do
  @moduledoc "A passkey or security key (WebAuthn credential) of a user or a platform admin."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "passkeys" do
    field :user_id, :binary_id
    field :platform_admin_id, :binary_id
    field :reseller_admin_id, :binary_id
    field :tenant_id, :binary_id
    field :credential_id, :binary
    field :public_key, :binary
    field :sign_count, :integer, default: 0
    field :aaguid, :binary
    field :name, :string
    field :last_used_at, :utc_datetime
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
