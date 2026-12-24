defmodule QPBX.Repo.Migrations.Scim do
  @moduledoc "Users kept by the company's directory over SCIM (#92, S-2), and disabled users."
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :disabled_at, :utc_datetime
      add :scim_username, :citext
      add :scim_external_id, :text
    end

    create unique_index(:users, [:tenant_id, :scim_username])

    alter table(:tenant_sso_settings) do
      add :scim_token_hash, :binary
      add :scim_last_used_at, :utc_datetime
    end

    create unique_index(:tenant_sso_settings, [:scim_token_hash])
  end
end
