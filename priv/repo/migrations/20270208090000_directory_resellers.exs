defmodule QPBX.Repo.Migrations.DirectoryResellers do
  @moduledoc """
  In a cell (#9): the mark of a copied reseller's password and logos, the one whose password and logos are
  here, and since when the directory has it no more.
  """
  use Ecto.Migration

  def change do
    alter table(:resellers) do
      add :directory_mark, :string
      add :directory_mark_taken, :string
      add :directory_removed_at, :utc_datetime
    end
  end
end
