defmodule QPBX.Repo.Migrations.ResellerNumbers do
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    # Whose pool the number is in; a company's number is always in its reseller's.
    alter table(:dids),
      do: add(:reseller_id, references(:resellers, type: :binary_id, on_delete: :nilify_all))

    create index(:dids, [:reseller_id])

    execute(
      "UPDATE dids SET reseller_id = t.reseller_id FROM tenants t WHERE t.id = dids.tenant_id",
      "SELECT 1"
    )

    # One policy for both scopes: a second one would be ORed with it and loosen it.
    execute(
      "ALTER POLICY tenant_isolation ON dids USING (#{both()}) WITH CHECK (#{both()})",
      "ALTER POLICY tenant_isolation ON dids USING (#{RLS.check()}) WITH CHECK (#{RLS.check()})"
    )
  end

  defp both,
    do:
      "CASE WHEN #{RLS.reseller()} IS NULL THEN #{RLS.check()} ELSE reseller_id = #{RLS.reseller()} END"
end
