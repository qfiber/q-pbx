defmodule QPBX.Repo.Migrations.RingGroupCallerHears do
  use Ecto.Migration

  # What a caller hears while a ring group rings: ringing, or the tenant's hold music.
  def change do
    alter table(:ring_groups) do
      add :caller_hears, :string, null: false, default: "ringing"
    end
  end
end
