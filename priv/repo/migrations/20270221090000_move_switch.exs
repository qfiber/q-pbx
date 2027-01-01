defmodule QPBX.Repo.Migrations.MoveSwitch do
  @moduledoc """
  The switch of a moving company (#10, M-3): on the directory and in both cells how far a try is, and in a cell
  whether a company is paused for it or has gone.
  """
  use Ecto.Migration

  def change do
    alter table(:tenants) do
      add :moving_at, :utc_datetime
      add :moved_to, :string
    end

    alter table(:directory_moves) do
      # What the old cell said last.
      add :old_said, :map, null: false, default: %{}
      # When the switch may begin, how it goes, and why the last try did not switch it.
      add :begin_at, :utc_datetime
      add :trunks, :map, null: false, default: %{}
      add :wait_minutes, :integer, null: false, default: 10
      add :pause_minutes, :integer, null: false, default: 10
      add :end_calls, :boolean, null: false, default: false
      add :problem, :string
      # Every begin is another try: what a cell says of an earlier one does not count.
      add :try, :integer, null: false, default: 0
      add :ready_at, :utc_datetime
      add :held_at, :utc_datetime
      add :moved_at, :utc_datetime
      add :arrived_at, :utc_datetime
    end

    drop unique_index(:directory_moves, [:organization_id], where: "state = 'preparing'")

    create unique_index(:directory_moves, [:organization_id],
             where: "state IN ('preparing', 'moving')"
           )

    alter table(:moves) do
      add :state, :string, null: false, default: "preparing"
      add :try, :integer, null: false, default: 0
      add :hold, :boolean, null: false, default: false
      add :end_calls, :boolean, null: false, default: false
      add :trunks, :map, null: false, default: %{}
      # The try for which this cell did its part before the switch.
      add :ready_try, :integer
      # In the new cell: the try whose last copy is here.
      add :copied_try, :integer
      add :arrived_at, :utc_datetime
    end
  end
end
