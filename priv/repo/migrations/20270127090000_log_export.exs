defmodule QPBX.Repo.Migrations.LogExport do
  @moduledoc """
  The audit log and the server's logs to an outside log server. Each audit entry keeps the
  transaction that wrote it, so the export reads them in an order in which none can appear behind
  the last one sent. Entries from before stay without one and are not sent.
  """
  use Ecto.Migration

  def change do
    alter table(:platform_settings) do
      add :syslog_audit, :boolean, null: false, default: false
      add :syslog_server_logs, :boolean, null: false, default: false
      add :syslog_ca_pem, :text
    end

    alter table(:audit_logs), do: add(:xid, :bigint)

    execute(
      "ALTER TABLE audit_logs ALTER COLUMN xid SET DEFAULT (pg_current_xact_id()::text::bigint)",
      "ALTER TABLE audit_logs ALTER COLUMN xid DROP DEFAULT"
    )

    create index(:audit_logs, [:xid, :inserted_at, :id], where: "xid IS NOT NULL")

    # One row: the last audit entry the log server took.
    create table(:audit_export, primary_key: false) do
      add :id, :boolean, primary_key: true, default: true
      add :xid, :bigint, null: false
      add :audit_at, :utc_datetime_usec, null: false
      add :audit_id, :binary_id, null: false
      add :sent_at, :utc_datetime
    end
  end
end
