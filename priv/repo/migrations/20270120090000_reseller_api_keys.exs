defmodule QPBX.Repo.Migrations.ResellerApiKeys do
  use Ecto.Migration
  alias QPBX.Repo.RLS

  # A reseller's key: reseller_id and no tenant; the platform's has neither.
  def change do
    alter table(:api_keys),
      do: add(:reseller_id, references(:resellers, type: :binary_id, on_delete: :delete_all))

    create index(:api_keys, [:reseller_id])

    create constraint(:api_keys, :one_owner, check: "num_nonnulls(tenant_id, reseller_id) <= 1")

    # One policy for both scopes: a second one would be ORed with it and loosen it.
    execute(
      "ALTER POLICY tenant_isolation ON api_keys USING (#{both()}) WITH CHECK (#{both()})",
      "ALTER POLICY tenant_isolation ON api_keys USING (#{RLS.check()}) WITH CHECK (#{RLS.check()})"
    )
  end

  defp both,
    do:
      "CASE WHEN #{RLS.reseller()} IS NULL THEN #{RLS.check()} ELSE reseller_id = #{RLS.reseller()} END"
end
