defmodule QPBX.Repo.Migrations.ReachList do
  use Ecto.Migration

  # What the list of Reach calls shows (#45): how each try ended, and a company's own test calls.
  def change do
    alter table(:reach_calls) do
      add :tried_outcomes, {:array, :string}, null: false, default: []
      add :test, :boolean, null: false, default: false
    end
  end
end
