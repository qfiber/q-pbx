defmodule QPBX.Repo.Migrations.DirectoryOpenAlerts do
  @moduledoc "Which alerts of no company are open in a cell, also those it does not tell in full (#9, G-7)."
  use Ecto.Migration

  def change do
    alter table(:directory_cells) do
      add :open_alerts, {:array, :binary_id}
    end
  end
end
