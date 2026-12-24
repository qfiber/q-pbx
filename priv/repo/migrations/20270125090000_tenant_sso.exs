defmodule QPBX.Repo.Migrations.TenantSso do
  @moduledoc "A company's single sign-on (#92), and the directory account a user is linked to."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:tenant_sso_settings, primary_key: false) do
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :issuer, :text, null: false
      add :client_id, :text, null: false
      add :client_secret, :binary, null: false
      add :provider, :map, null: false
      add :email_domains, {:array, :string}, null: false
      add :create_users, :boolean, null: false, default: true
      add :required, :boolean, null: false, default: false
      add :groups_claim, :string, null: false, default: "groups"
      add :admin_groups, {:array, :text}, null: false, default: []
      add :user_groups, {:array, :text}, null: false, default: []
      timestamps(type: :utc_datetime)
    end

    RLS.enable("tenant_sso_settings")

    alter table(:users) do
      add :sso_subject, :text
    end

    create unique_index(:users, [:tenant_id, :sso_subject])
  end
end
