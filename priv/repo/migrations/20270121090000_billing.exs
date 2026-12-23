defmodule QPBX.Repo.Migrations.Billing do
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    alter table(:platform_settings), do: add(:billing_currency, :string)

    create table(:billing_prices, primary_key: false) do
      add :plan_id, references(:plans, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :monthly, :decimal, null: false
      add :included_extensions, :integer, null: false, default: 0
      add :extension_price, :decimal, null: false, default: 0
      add :included_minutes, :integer, null: false, default: 0
      add :included_classes, {:array, :string}, null: false, default: []
      add :minute_prices, :map, null: false, default: %{}
      timestamps(type: :utc_datetime)
    end

    create table(:billing_discounts, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all)
      add :reseller_id, references(:resellers, type: :binary_id, on_delete: :delete_all)
      add :percent, :decimal, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:billing_discounts, [:tenant_id])
    create unique_index(:billing_discounts, [:reseller_id])

    create constraint(:billing_discounts, :one_owner,
             check: "num_nonnulls(tenant_id, reseller_id) = 1"
           )

    RLS.enable("billing_discounts")

    # No foreign keys and the names kept: a company deleted during the month is still charged.
    create table(:billing_days, primary_key: false) do
      add :tenant_id, :binary_id, primary_key: true
      add :day, :date, primary_key: true
      add :tenant_name, :string, null: false
      add :reseller_id, :binary_id
      add :reseller_name, :string
      add :plan_id, :binary_id
      add :extensions, :integer, null: false
      add :suspended, :boolean, null: false
      add :seconds, :map, null: false, default: %{}
    end

    create index(:billing_days, [:day])
    RLS.enable("billing_days")
  end
end
