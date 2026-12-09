defmodule QPBX.Repo.Migrations.QueueReports do
  @moduledoc "What the queue reports (#37) need and the tables did not hold."
  use Ecto.Migration

  def change do
    alter table(:queues) do
      # A call answered within this many seconds counts as answered in time.
      add :target_seconds, :integer, null: false, default: 20
    end

    alter table(:queue_calls) do
      # The agents whose phones rang for this caller and were not answered, once per time.
      add :missed, {:array, :binary_id}, null: false, default: []
      # The agent's rest after the call, as the queue was set then (answered calls).
      add :wrapup_seconds, :integer
    end
  end
end
