defmodule QPBX.Repo.Migrations.DirectoryDatabase do
  @moduledoc "Which history the directory's database is in, as a cell heard it last (#9, G-8)."
  use Ecto.Migration

  def change do
    alter table(:directory_membership) do
      add :database, :string
    end
  end
end
