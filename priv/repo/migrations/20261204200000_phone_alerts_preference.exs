defmodule QPBX.Repo.Migrations.PhoneAlertsPreference do
  use Ecto.Migration

  # A person may switch off the alerts about phones (offline, left at an old address): a mobile
  # app that comes and goes all day would raise them constantly.
  def change do
    alter table(:notification_preferences) do
      add :phone_alerts, :boolean, null: false, default: true
    end
  end
end
