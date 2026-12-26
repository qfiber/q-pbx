defmodule QPBX.Repo.Migrations.DirectoryLimits do
  @moduledoc """
  On the directory (#9): a removed cell keeps its names, each cell's answers that a name is taken
  are counted by the hour, and the platform's limits of both.
  """
  use Ecto.Migration

  def change do
    alter table(:directory_cells) do
      add :removed_at, :utc_datetime
      add :taken_since, :utc_datetime
      add :taken_count, :integer, null: false, default: 0
    end

    alter table(:platform_limits) do
      add :directory_names_per_cell, :integer, null: false, default: 200_000
      add :directory_taken_per_hour, :integer, null: false, default: 1_000
    end
  end
end
