defmodule QPBX.Repo.Migrations.Conferences do
  @moduledoc "Conference rooms (#32): PINs for participants and moderators, stored hashed."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:conferences, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      # Callable from phones like an extension (optional).
      add :number, :string
      add :pin_hash, :string
      add :moderator_pin_hash, :string
      # Participants wait (hearing a notice) until a moderator joins.
      add :wait_for_moderator, :boolean, null: false, default: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:conferences, [:tenant_id, :name])
    create unique_index(:conferences, [:tenant_id, :number], where: "number IS NOT NULL")
    RLS.enable("conferences")
  end
end
