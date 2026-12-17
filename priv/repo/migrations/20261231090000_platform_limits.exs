defmodule QPBX.Repo.Migrations.PlatformLimits do
  @moduledoc "The platform's limits that were fixed in code (#71): one row, what they were as defaults."
  use Ecto.Migration

  def change do
    create table(:platform_limits, primary_key: false) do
      add :id, :boolean, primary_key: true, default: true
      add :login_failures, :integer, null: false, default: 5
      add :login_block_hours, :integer, null: false, default: 1
      add :login_next_block_hours, :integer, null: false, default: 24
      add :session_hours, :integer, null: false, default: 12
      add :session_idle_minutes, :integer, null: false, default: 15
      add :poor_calls, :integer, null: false, default: 3
      add :poor_calls_minutes, :integer, null: false, default: 15
      add :crashes, :integer, null: false, default: 3
      add :crashes_minutes, :integer, null: false, default: 5
      add :phone_offline_minutes, :integer, null: false, default: 15
      add :alert_repeat_minutes, :integer, null: false, default: 15
      add :alert_emails_per_hour, :integer, null: false, default: 20
      add :api_requests_per_minute, :integer, null: false, default: 600
      add :webhook_retry_hours, :integer, null: false, default: 24
      add :fax_upload_mb, :integer, null: false, default: 20
      add :audio_upload_mb, :integer, null: false, default: 5
      timestamps(type: :utc_datetime)
    end

    create constraint(:platform_limits, :one_row, check: "id")

    execute "INSERT INTO platform_limits (id, inserted_at, updated_at) VALUES (true, now(), now())",
            ""

    alter table(:fraud_settings) do
      add :spike_minutes, :integer, null: false, default: 10
    end

    alter table(:fax_mail_settings) do
      add :message_mb, :integer, null: false, default: 10
    end

    alter table(:edge_settings) do
      add :registration_min_seconds, :integer, null: false, default: 60
      add :registration_max_seconds, :integer, null: false, default: 3600
    end

    # Kamailio reads these two at its start and when a phone's connection is kept open.
    execute view(
              ",\n('registration_min_seconds', 1, s.registration_min_seconds::text),\n('registration_max_seconds', 1, s.registration_max_seconds::text)"
            ),
            view("")
  end

  defp view(more) do
    """
    CREATE OR REPLACE VIEW kamailio.settings AS
      SELECT k AS key_name, 0 AS key_type, t AS value_type, v AS key_value, 0 AS expires
        FROM public.edge_settings s,
             LATERAL (VALUES
               ('flood_requests', 1, s.flood_requests::text),
               ('register_per_minute', 1, s.register_per_minute::text),
               ('invite_per_minute', 1, s.invite_per_minute::text),
               ('auth_failures_port', 1, s.auth_failures_port::text),
               ('auth_failures_ip', 1, s.auth_failures_ip::text),
               ('ban_seconds', 1, s.ban_seconds::text),
               ('scanner_agents', 0, s.scanner_agents)#{more}) AS x(k, t, v)
    """
  end
end
