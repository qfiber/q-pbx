defmodule QPBX.Repo.Migrations.ReachRules do
  use Ecto.Migration
  alias QPBX.Repo.RLS

  # The rules every Reach call obeys (#44): the company's settings, the numbers not to call
  # again, when a waiting call is due, and each time it was tried.
  def change do
    alter table(:reach_calls) do
      add :time_zone, :string
      # Set while it waits; null once handed to be dialled.
      add :due_at, :utc_datetime
      add :expires_at, :utc_datetime
      add :tried_at, {:array, :utc_datetime}, null: false, default: []
    end

    create index(:reach_calls, [:tenant_id, :due_at], where: "due_at IS NOT NULL")
    create index(:reach_calls, [:tenant_id], where: "due_at IS NULL AND status <> 'done'")
    create index(:reach_calls, [:tenant_id, :number])
    create index(:reach_calls, [:tenant_id, :updated_at])

    alter table(:plans) do
      add :reach_calls_per_month, :integer
    end

    create table(:reach_settings, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :rules, {:array, :map}, null: false, default: []
      add :use_holidays, :boolean, null: false
      add :time_zone, :string
      add :outside_hours, :string, null: false
      add :max_wait_hours, :integer, null: false
      add :calls_per_number, :integer
      add :per_number_hours, :integer, null: false
      add :at_once, :integer, null: false
      add :per_minute, :integer, null: false
      add :retries, :integer, null: false
      add :retry_outcomes, {:array, :string}, null: false, default: []
      add :retry_minutes, :integer, null: false
      add :ring_seconds, :integer, null: false
      add :from_number, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:reach_settings, [:tenant_id])
    RLS.enable(:reach_settings)

    create table(:reach_opt_outs, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :number, :string, null: false
      add :source, :string, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:reach_opt_outs, [:tenant_id, :number])
    RLS.enable(:reach_opt_outs)
  end
end
