defmodule QPBX.Repo.Migrations.CallSettings do
  @moduledoc "How a company's calls behave, until now fixed in the code (#71)."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:call_settings, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :voicemail_max_seconds, :integer, null: false, default: 180
      add :voicemail_silence_seconds, :integer, null: false, default: 5
      add :voicemail_pin_tries, :integer, null: false, default: 3
      add :wakeup_tries, :integer, null: false, default: 4
      add :wakeup_retry_minutes, :integer, null: false, default: 5
      add :wakeup_ring_seconds, :integer, null: false, default: 45
      add :click_ring_seconds, :integer, null: false, default: 30
      add :paging_ring_seconds, :integer, null: false, default: 10
      add :intercom_ring_seconds, :integer, null: false, default: 20
      add :announce_max_seconds, :integer, null: false, default: 30
      add :ivr_digit_seconds, :integer, null: false, default: 2
      add :conference_pin_tries, :integer, null: false, default: 3
      add :queue_retry_seconds, :integer, null: false, default: 3
      add :queue_away_seconds, :integer, null: false, default: 30
      add :emergency_callback_minutes, :integer, null: false, default: 60
      timestamps(type: :utc_datetime)
    end

    create unique_index(:call_settings, [:tenant_id])
    RLS.enable("call_settings")
  end
end
