defmodule QPBX.Repo.Migrations.BillingOverCells do
  @moduledoc """
  Statements over the cells of a directory (#9, G-7). On the directory: the cell a day came from, and what each cell
  gave of a month. In a cell: which months its directory bills, and which companies it bills itself.
  """
  use Ecto.Migration

  def change do
    alter table(:billing_days) do
      add :cell_id, :binary_id
      # On a statement its cell approved.
      add :billed, :boolean, null: false, default: false
      # On a plan or under a reseller of this installation's own.
      add :own, :boolean, null: false, default: false
    end

    create index(:billing_days, [:cell_id, :day])

    # The days no statement is approved for yet, as they are recorded from this release on.
    execute(
      """
      UPDATE billing_days d SET own = true
      WHERE d.day >= date_trunc('month', now() AT TIME ZONE 'UTC') - interval '1 month'
        AND (EXISTS (SELECT 1 FROM plans p WHERE p.id = d.plan_id AND NOT p.from_directory)
          OR EXISTS (SELECT 1 FROM resellers r WHERE r.id = d.reseller_id AND NOT r.from_directory))
      """,
      ""
    )

    # A customer's month may have a further statement, for companies that came after one was approved; one draft at a time.
    alter table(:billing_statements) do
      add :further, :boolean, null: false, default: false
      # Null: approved by a release before this one, when a month had one statement.
      add :free, {:array, :binary_id}
    end

    for customer <- [:tenant_id, :reseller_id] do
      drop unique_index(:billing_statements, [:month, customer])
      create unique_index(:billing_statements, [:month, customer], where: "NOT further")

      create unique_index(:billing_statements, [:month, customer],
               where: "status = 'draft'",
               name: "billing_statements_draft_#{customer}_index"
             )
    end

    # Of companies without a reseller, set in their cell.
    create table(:billing_cell_discounts, primary_key: false) do
      add :cell_id, :binary_id, primary_key: true
      add :tenant_id, :binary_id, primary_key: true
      add :percent, :decimal, null: false
    end

    # No foreign key: a cell that is gone keeps the months it gave.
    create table(:billing_sources, primary_key: false) do
      add :cell_id, :binary_id, primary_key: true
      add :month, :date, primary_key: true
      add :cell, :string, null: false
      add :until, :date
      add :given, :boolean, null: false, default: false
      add :elsewhere, :boolean, null: false, default: false
      # Only the cell says so: an admin decides.
      add :claimed, :boolean, null: false, default: false
      add :drafted, :boolean, null: false, default: false
      add :behind, {:array, :binary_id}, null: false, default: []
      add :error, :text
      add :refused, :text
      # An older month is asked for once a day.
      add :asked, :date
      # How many companies it bills itself.
      add :own, :integer, null: false, default: 0
    end

    # A row for each stay in a directory.
    create table(:billing_handover) do
      add :directory, :binary, null: false
      add :since, :date, null: false
      add :until, :date
    end

    # No foreign keys: the days of a reseller still come after it is deleted, also from its cell joined anew.
    create table(:directory_reseller_months, primary_key: false) do
      add :cell_id, :binary_id, primary_key: true
      add :reseller_id, :binary_id, primary_key: true
      add :month, :date, primary_key: true
      add :name, :string, null: false
      add :cell, :string, null: false
    end

    # A cell from before this release has made its older statements itself.
    execute(
      """
      INSERT INTO billing_handover (directory, since)
      SELECT sha256(authority), date_trunc('month', now() AT TIME ZONE 'UTC')::date FROM directory_membership
      """,
      ""
    )
  end
end
