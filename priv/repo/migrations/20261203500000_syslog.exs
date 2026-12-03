defmodule QPBX.Repo.Migrations.Syslog do
  use Ecto.Migration

  # Call and fax records to a syslog server (QPBX.Integrations.Syslog): off until set.
  def change do
    alter table(:platform_settings) do
      add :syslog_enabled, :boolean, null: false, default: false
      add :syslog_host, :string
      add :syslog_port, :integer
      add :syslog_transport, :string, null: false, default: "udp"
    end
  end
end
