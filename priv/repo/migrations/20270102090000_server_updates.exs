defmodule QPBX.Repo.Migrations.ServerUpdates do
  @moduledoc "Operating system updates waiting on each server (#72), and the two settings about them."
  use Ecto.Migration

  def change do
    create table(:server_updates, primary_key: false) do
      add :server, :string, primary_key: true
      add :name, :string, null: false
      add :packages, {:array, :map}, null: false, default: []
      add :restart, :map
      add :error, :text
      add :checked_at, :utc_datetime
      add :told_about, {:array, :string}, null: false, default: []
      add :weekly_told_at, :utc_datetime
      timestamps(type: :utc_datetime)
    end

    alter table(:platform_settings) do
      add :os_update_checks, :integer, null: false, default: 7
      add :os_update_alerts, :boolean, null: false, default: true
    end
  end
end
