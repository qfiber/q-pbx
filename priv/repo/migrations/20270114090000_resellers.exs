defmodule QPBX.Repo.Migrations.Resellers do
  use Ecto.Migration

  def change do
    create table(:resellers, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :name, :string, null: false
      add :slug, :string, null: false
      add :plan_ids, {:array, :binary_id}, null: false, default: []
      add :max_tenants, :integer
      add :max_extensions, :integer
      add :max_numbers, :integer
      add :max_concurrent_calls, :integer
      timestamps(type: :utc_datetime)
    end

    create unique_index(:resellers, [:slug])
    create unique_index(:resellers, [:name])

    alter table(:tenants) do
      add :reseller_id, references(:resellers, type: :binary_id, on_delete: :restrict)
    end

    create index(:tenants, [:reseller_id])
  end
end
