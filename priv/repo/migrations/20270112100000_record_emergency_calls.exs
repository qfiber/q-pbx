defmodule QPBX.Repo.Migrations.RecordEmergencyCalls do
  use Ecto.Migration

  def change do
    alter table(:platform_settings) do
      add :record_emergency_calls, :boolean, null: false, default: false
    end
  end
end
