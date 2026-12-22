defmodule QPBX.Repo.Migrations.ResellerScope do
  use Ecto.Migration

  def change do
    # Who suspended it: a reseller cannot lift the platform's suspension.
    alter table(:tenants), do: add(:suspended_by, :string)

    execute(
      "UPDATE tenants SET suspended_by = 'platform' WHERE suspended_at IS NOT NULL",
      "SELECT 1"
    )

    # The reseller at the time of the change (no foreign key: entries outlive it).
    alter table(:audit_logs), do: add(:reseller_id, :binary_id)
    create index(:audit_logs, [:reseller_id, :inserted_at])

    # One policy for both: a second one would be ORed with tenant_isolation and loosen it.
    execute(
      "ALTER POLICY tenant_isolation ON tenants USING (#{tenants()}) WITH CHECK (#{tenants()})",
      "ALTER POLICY tenant_isolation ON tenants USING (#{own_row()}) WITH CHECK (#{own_row()})"
    )

    QPBX.Repo.RLS.enable_reseller("resellers", "id")

    # Beside tenant_isolation (policies are ORed): a reseller scope reads its own entries.
    execute(
      "CREATE POLICY reseller_reads ON audit_logs FOR SELECT USING (reseller_id = #{QPBX.Repo.RLS.reseller()})",
      "DROP POLICY reseller_reads ON audit_logs"
    )
  end

  defp own_row, do: QPBX.Repo.RLS.check("id")

  defp tenants do
    reseller = QPBX.Repo.RLS.reseller()
    "CASE WHEN #{reseller} IS NULL THEN #{own_row()} ELSE reseller_id = #{reseller} END"
  end
end
