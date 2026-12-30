defmodule QPBX.Repo.Migrations.DirectoryFirstCell do
  @moduledoc """
  An installation becomes the first cell of a new directory (#9, G-8): on the directory whether it still has to
  hand up its settings, and which resellers an admin took out of a cell; in the cell which resellers it had itself before, and on both sides which of their admins came with them.
  """
  use Ecto.Migration

  def change do
    alter table(:directory_cells) do
      add :hand_up, :string
      add :resellers_out, {:array, :binary_id}, null: false, default: []
    end

    alter table(:resellers), do: add(:moved, :boolean, null: false, default: false)
    alter table(:reseller_admins), do: add(:handed_up, :boolean, null: false, default: false)
  end
end
