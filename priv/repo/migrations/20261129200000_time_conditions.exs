defmodule QPBX.Repo.Migrations.TimeConditions do
  @moduledoc "Time conditions (weekly schedules, an override) and a tenant's holidays (4-3)."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:time_conditions, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      # *28<code> from a phone switches "closed now" on and off (optional).
      add :code, :integer
      # Open hours: [%{days: [1..7], from: "09:00", to: "17:00"}], in the tenant's time zone.
      add :rules, :map, null: false, default: fragment("'[]'::jsonb")
      add :use_holidays, :boolean, null: false, default: true
      # nil: the schedule decides; "closed" or "open": forced until switched back.
      add :override, :string
      add :open_type, :string
      add :open_id, :binary_id
      add :open_number, :string
      add :closed_type, :string
      add :closed_id, :binary_id
      add :closed_number, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:time_conditions, [:tenant_id, :name])
    create unique_index(:time_conditions, [:tenant_id, :code], where: "code IS NOT NULL")
    RLS.enable("time_conditions")

    create table(:holidays, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :starts_on, :date, null: false
      add :ends_on, :date, null: false
      timestamps(type: :utc_datetime)
    end

    create index(:holidays, [:tenant_id, :starts_on])
    RLS.enable("holidays")
  end
end
