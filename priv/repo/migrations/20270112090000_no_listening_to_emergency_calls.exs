defmodule QPBX.Repo.Migrations.NoListeningToEmergencyCalls do
  use Ecto.Migration

  # Who rang, listening in, on an emergency call (#59): nobody may any more.
  def change do
    alter table(:tenants) do
      remove :emergency_notify_type, :string
      remove :emergency_notify_id, :binary_id
    end
  end
end
