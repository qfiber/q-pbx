defmodule QPBX.Repo.Migrations.EmergencyNotify do
  @moduledoc "Who rings, listening in, when one of a company's phones calls an emergency number (#59)."
  use Ecto.Migration

  def change do
    alter table(:tenants) do
      # "extension" or "ring_group", and its id; nil: nobody rings.
      add :emergency_notify_type, :string
      add :emergency_notify_id, :binary_id
    end
  end
end
