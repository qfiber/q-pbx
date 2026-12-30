defmodule QPBX.Repo.Migrations.DirectoryAlerts do
  @moduledoc "A cell's alerts of no company, told by its directory (#9, G-7), and when a silent cell is one."
  use Ecto.Migration

  def change do
    alter table(:directory_cells) do
      add :alerts, {:array, :map}, null: false, default: []
    end

    alter table(:directory_membership) do
      add :tells_alerts, :boolean, null: false, default: false
    end

    alter table(:platform_limits) do
      add :directory_silent_minutes, :integer, null: false, default: 10
    end
  end
end
