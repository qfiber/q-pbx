defmodule QPBX.Repo.Migrations.DirectoryCallShares do
  @moduledoc """
  A reseller's calls at once over all cells (#9, G-7). On the directory: the share each cell may believe it has. In
  a cell: its own, nil when no directory ever told one.
  """
  use Ecto.Migration

  def change do
    create table(:directory_call_shares, primary_key: false) do
      for {field, table} <- [reseller_id: :resellers, cell_id: :directory_cells] do
        add field, references(table, type: :binary_id, on_delete: :delete_all), primary_key: true
      end

      for field <- [:share, :grant, :used], do: add(field, :integer, null: false, default: 0)
      add :asking, :boolean, null: false, default: false
      for field <- [:raised_at, :heard_at, :waiting_at], do: add(field, :utc_datetime_usec)
    end

    create index(:directory_call_shares, [:cell_id])

    alter table(:resellers) do
      add :calls_share, :integer
      add :calls_grant, :integer, null: false, default: 0
      add :calls_proof, :string
    end
  end
end
