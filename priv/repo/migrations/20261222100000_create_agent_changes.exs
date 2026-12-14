defmodule QPBX.Repo.Migrations.CreateAgentChanges do
  use Ecto.Migration
  alias QPBX.Repo.RLS

  # Changes an AI agent (an MCP client with a company key) asked for that wait for a person.
  def change do
    alter table(:tenants) do
      # Every agent change waits for approval, not only the risky ones.
      add :agent_changes_approval, :boolean, null: false, default: false
    end

    create table(:agent_changes, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :api_key_id, :binary_id, null: false
      add :api_key_name, :string, null: false
      add :tool, :string, null: false
      add :method, :string, null: false
      add :path, :string, null: false
      add :body, :map, null: false, default: %{}
      add :summary, :text, null: false
      # pending, applied, failed, rejected (expired: pending past expires_at)
      add :state, :string, null: false, default: "pending"
      add :result, :map
      add :decided_by_id, :binary_id
      add :decided_by_name, :string
      add :decided_at, :utc_datetime
      add :expires_at, :utc_datetime, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:agent_changes, [:tenant_id, :inserted_at])
    RLS.enable("agent_changes")
  end
end
