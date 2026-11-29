defmodule QPBX.Repo.Migrations.ParkingLots do
  @moduledoc "A tenant's call parking: the number to park on, its slots, the timeout (4-6)."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:parking_lots, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :enabled, :boolean, null: false, default: true
      add :number, :string, null: false, default: "70"
      add :first_slot, :integer, null: false, default: 71
      add :slots, :integer, null: false, default: 8
      add :timeout_seconds, :integer, null: false, default: 45
      timestamps(type: :utc_datetime)
    end

    create unique_index(:parking_lots, [:tenant_id])
    RLS.enable("parking_lots")
  end
end
