defmodule QPBX.Repo.Migrations.DirectoryIndex do
  @moduledoc """
  The directory's index (#9, G-2): which cell each name is in. On a cell, how its last
  reconciliation went. Empty everywhere else.
  """
  use Ecto.Migration

  def change do
    create table(:directory_entries, primary_key: false) do
      add :kind, :string, primary_key: true
      add :value, :string, primary_key: true

      add :cell_id, references(:directory_cells, type: :binary_id, on_delete: :delete_all),
        null: false

      add :organization_id, :binary_id
      add :ticket, :bigint, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:directory_entries, [:cell_id])

    alter table(:directory_membership) do
      add :reconciled_at, :utc_datetime
      add :conflict_count, :integer, null: false, default: 0
      add :conflicts, {:array, :map}, null: false, default: []
    end
  end
end
