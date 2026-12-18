defmodule QPBX.Repo.Migrations.RoutineBanAlerts do
  use Ecto.Migration

  # Bans that worked became information, and an office address spared its own warning kind;
  # alerts still open take the new severity (repeats keep a row's own).
  def up do
    execute("""
    UPDATE alerts SET kind = 'office_ip_limit', severity = 'warning'
    WHERE kind = 'sip_attack' AND key LIKE 'office_ip:%'
    """)

    execute(
      "UPDATE alerts SET severity = 'info' WHERE kind = 'sip_attack' AND state <> 'resolved'"
    )
  end

  def down, do: :ok
end
