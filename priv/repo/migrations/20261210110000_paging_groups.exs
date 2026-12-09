defmodule QPBX.Repo.Migrations.PagingGroups do
  @moduledoc "Paging groups (#39): a number that speaks to several desk phones at once."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:paging_groups, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      # What phones dial.
      add :number, :string, null: false
      add :extension_ids, {:array, :binary_id}, null: false, default: []
      timestamps(type: :utc_datetime)
    end

    create unique_index(:paging_groups, [:tenant_id, :name])
    create unique_index(:paging_groups, [:tenant_id, :number])
    RLS.enable("paging_groups")
  end
end
