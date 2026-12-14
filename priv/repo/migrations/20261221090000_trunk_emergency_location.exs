defmodule QPBX.Repo.Migrations.TrunkEmergencyLocation do
  use Ecto.Migration

  # How a trunk's emergency calls carry the caller's location (#61): none, with_call (PIDF-LO
  # by value) or by_number (the carrier keeps an address per number, #62).
  def change do
    alter table(:trunks) do
      add :emergency_location, :string, null: false, default: "none"
    end
  end
end
