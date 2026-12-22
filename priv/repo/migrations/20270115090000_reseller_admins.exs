defmodule QPBX.Repo.Migrations.ResellerAdmins do
  use Ecto.Migration

  # A reseller's admins (docs/RESELLERS.md, R-2): accounts as platform admins, one reseller each.
  def change do
    create table(:reseller_admins, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :reseller_id, references(:resellers, type: :binary_id, on_delete: :delete_all),
        null: false

      add :email, :citext, null: false
      add :name, :string, null: false
      add :hashed_password, :string
      add :locale, :string, null: false, default: "en"
      add :totp_secret, :binary
      add :totp_last_used_at, :utc_datetime
      add :recovery_codes, {:array, :string}, null: false, default: []
      add :setup_link_counter, :integer, null: false, default: 0
      add :login_ips, {:array, :string}, null: false, default: []
      timestamps(type: :utc_datetime)
    end

    create unique_index(:reseller_admins, [:email])
    create index(:reseller_admins, [:reseller_id])

    alter table(:passkeys) do
      add :reseller_admin_id,
          references(:reseller_admins, type: :binary_id, on_delete: :delete_all)
    end

    create index(:passkeys, [:reseller_admin_id])
    drop constraint(:passkeys, :one_account)

    create constraint(:passkeys, :one_account,
             check: "num_nonnulls(user_id, platform_admin_id, reseller_admin_id) = 1"
           )
  end
end
