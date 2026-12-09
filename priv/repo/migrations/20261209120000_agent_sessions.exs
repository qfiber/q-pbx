defmodule QPBX.Repo.Migrations.AgentSessions do
  @moduledoc "Queue agents' statuses (#35): one row per period, the open one is the status now."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:agent_sessions, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      # Not a foreign key: the reports outlive a deleted extension.
      add :extension_id, :binary_id, null: false
      # available, paused (with a reason or none), logged_out.
      add :status, :string, null: false
      add :reason, :string
      add :started_at, :utc_datetime_usec, null: false
      add :ended_at, :utc_datetime_usec
    end

    create unique_index(:agent_sessions, [:extension_id], where: "ended_at IS NULL")
    create index(:agent_sessions, [:tenant_id, :extension_id, :started_at])
    RLS.enable("agent_sessions")
  end
end
