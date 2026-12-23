defmodule QPBX.Repo.Migrations.BillingStatementApproval do
  use Ecto.Migration

  def change do
    alter table(:billing_statements) do
      add :number, :integer
      add :approved_at, :utc_datetime
    end

    create unique_index(:billing_statements, [:number])
    create index(:billing_statements, [:inserted_at, :id])

    create constraint(:billing_statements, :approved_numbered,
             check: "(status = 'approved') = (number IS NOT NULL AND approved_at IS NOT NULL)"
           )
  end
end
