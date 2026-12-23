defmodule QPBX.Repo.Migrations.BillingStatements do
  use Ecto.Migration
  alias QPBX.Repo.RLS

  # No foreign keys: a statement outlives its customer.
  def change do
    create table(:billing_statements, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :month, :date, null: false
      add :tenant_id, :binary_id
      add :reseller_id, :binary_id
      add :customer_name, :string, null: false
      add :currency, :string, null: false
      add :sections, {:array, :map}, null: false, default: []
      add :subtotal, :decimal, null: false
      add :discount_percent, :decimal
      add :discount, :decimal, null: false
      add :total, :decimal, null: false
      add :status, :string, null: false, default: "draft"
      timestamps(type: :utc_datetime)
    end

    create unique_index(:billing_statements, [:month, :tenant_id])
    create unique_index(:billing_statements, [:month, :reseller_id])

    create constraint(:billing_statements, :one_customer,
             check: "num_nonnulls(tenant_id, reseller_id) = 1"
           )

    RLS.enable("billing_statements")

    # A reseller scope sees its own; one policy, since two would be ORed.
    execute(
      "ALTER POLICY tenant_isolation ON billing_statements USING (#{both()}) WITH CHECK (#{both()})",
      "ALTER POLICY tenant_isolation ON billing_statements USING (#{RLS.check()}) WITH CHECK (#{RLS.check()})"
    )
  end

  defp both,
    do:
      "CASE WHEN #{RLS.reseller()} IS NULL THEN #{RLS.check()} ELSE reseller_id = #{RLS.reseller()} END"
end
