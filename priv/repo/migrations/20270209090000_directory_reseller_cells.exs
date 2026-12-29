defmodule QPBX.Repo.Migrations.DirectoryResellerCells do
  @moduledoc "On the directory (#9): the cells each reseller may be in; none unless a platform admin chose them."
  use Ecto.Migration

  def change do
    create table(:directory_reseller_cells, primary_key: false) do
      for {field, table} <- [reseller_id: :resellers, cell_id: :directory_cells] do
        add field, references(table, type: :binary_id, on_delete: :delete_all), primary_key: true
      end
    end

    create index(:directory_reseller_cells, [:cell_id])
  end
end
