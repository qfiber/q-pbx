defmodule QPBX.Repo.Migrations.CdrDestinationClass do
  use Ecto.Migration

  # On a leg to a carrier (not an emergency call's): what billing counts.
  def change do
    alter table(:cdrs) do
      add :destination_class, :string
    end
  end
end
