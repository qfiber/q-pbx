defmodule QPBX.Repo.Migrations.AutoUpdates do
  use Ecto.Migration

  # Automatic updates (qpbx upgrade, run by its hourly timer): off, notify, security or all,
  # in the hour (server time) chosen here.
  def change do
    alter table(:platform_settings) do
      add :auto_update, :string, null: false, default: "off"
      add :auto_update_hour, :integer, null: false, default: 3
    end
  end
end
