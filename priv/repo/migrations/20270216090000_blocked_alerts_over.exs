defmodule QPBX.Repo.Migrations.BlockedAlertsOver do
  @moduledoc "Alerts about blocked addresses stayed open for ever: the old ones end here, without an email for each."
  use Ecto.Migration

  def change, do: execute(old_ones(), "")

  def old_ones do
    """
    UPDATE alerts SET state = 'resolved', resolved_at = now() AT TIME ZONE 'utc'
    WHERE kind IN ('brute_force', 'sip_attack') AND state <> 'resolved'
      AND updated_at < now() AT TIME ZONE 'utc' - interval '1 day'
    """
  end
end
