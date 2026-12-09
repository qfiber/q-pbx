defmodule QPBX.Repo.Migrations.QueueAnnouncements do
  @moduledoc "How often a waiting caller hears their position and estimated wait (#38)."
  use Ecto.Migration

  def change do
    alter table(:queues) do
      # Every so many seconds; null: never.
      add :announce_seconds, :integer
    end
  end
end
