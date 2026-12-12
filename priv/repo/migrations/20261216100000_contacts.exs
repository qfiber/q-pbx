defmodule QPBX.Repo.Migrations.Contacts do
  @moduledoc "The company phonebook (#50): contacts that name callers and phones show."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:contacts, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :company, :string
      # E.164, the first is the main number (speed dial calls it).
      add :numbers, {:array, :string}, null: false, default: []
      # A short number any extension dials to call the main number.
      add :speed_dial, :string
      timestamps(type: :utc_datetime)
    end

    create index(:contacts, [:tenant_id, :name])
    create unique_index(:contacts, [:tenant_id, :speed_dial])
    RLS.enable("contacts")
  end
end
