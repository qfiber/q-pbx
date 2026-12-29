defmodule QPBX.Repo.Migrations.DirectoryResellerCounts do
  @moduledoc """
  A reseller's limits over all cells (#9, G-6). On the directory: what each cell said last that a reseller has in
  it. In a cell: what it has in the others. And the page a pass opens.
  """
  use Ecto.Migration

  def change do
    alter table(:directory_reseller_cells) do
      for kind <- [:tenants, :extensions, :numbers],
          do: add(kind, :integer, null: false, default: 0)
    end

    alter table(:resellers) do
      for kind <- [:tenants, :extensions, :numbers],
          do: add(:"elsewhere_#{kind}", :integer, null: false, default: 0)
    end

    alter table(:directory_passes) do
      add :page, :string
    end
  end
end
