defmodule QPBX.Repo.Migrations.CreatePasskeys do
  use Ecto.Migration
  alias QPBX.Repo.RLS

  # WebAuthn credentials (passkeys, security keys): a second factor next to the app's codes.
  def change do
    create table(:passkeys, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all)

      add :platform_admin_id,
          references(:platform_admins, type: :binary_id, on_delete: :delete_all)

      # NULL for platform admins.
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all)
      add :credential_id, :binary, null: false
      # The COSE public key (not secret), as an Erlang term.
      add :public_key, :binary, null: false
      add :sign_count, :bigint, null: false, default: 0
      add :aaguid, :binary
      add :name, :string, null: false
      add :last_used_at, :utc_datetime
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create constraint(:passkeys, :one_account,
             check: "num_nonnulls(user_id, platform_admin_id) = 1"
           )

    create unique_index(:passkeys, [:credential_id])
    create index(:passkeys, [:user_id])
    create index(:passkeys, [:platform_admin_id])
    RLS.enable("passkeys")
  end
end
