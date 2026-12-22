defmodule QPBX.Repo.Migrations.CrmConnections do
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:crm_connections, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :provider, :string, null: false
      add :token, :binary
      add :enabled, :boolean, null: false, default: true
      add :paused_at, :utc_datetime
      add :last_error, :string
      add :last_ok_at, :utc_datetime
      timestamps(type: :utc_datetime)
    end

    create unique_index(:crm_connections, [:tenant_id, :provider])
    RLS.enable("crm_connections")

    create table(:crm_calls, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false

      add :connection_id, references(:crm_connections, type: :binary_id, on_delete: :delete_all),
        null: false

      add :call_id, :uuid, null: false
      add :status, :string, null: false, default: "pending"
      add :call, :map, null: false
      add :contact_id, :string
      add :crm_id, :string
      add :error, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:crm_calls, [:connection_id, :call_id])
    create index(:crm_calls, [:tenant_id, :inserted_at])
    RLS.enable("crm_calls")
  end
end
