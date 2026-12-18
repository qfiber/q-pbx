defmodule QPBX.Repo.Migrations.WakeupSnooze do
  use Ecto.Migration

  # #71: how long a snoozed wake-up call waits, fixed at 10 minutes until now.
  def change do
    alter table(:call_settings) do
      add :wakeup_snooze_minutes, :integer, null: false, default: 10
    end
  end
end
