defmodule QPBX.Repo.Migrations.RingGroups do
  @moduledoc "Ring groups: several phones or outside numbers rung for one call (4-2)."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:ring_groups, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      # Callable from phones like an extension (optional).
      add :number, :string
      add :strategy, :string, null: false, default: "all"
      add :ring_seconds, :integer, null: false, default: 20
      # Ordered: [%{type: "extension" | "external", extension_id, number}].
      add :members, :map, null: false, default: fragment("'[]'::jsonb")
      add :no_answer_type, :string
      add :no_answer_id, :binary_id
      add :no_answer_number, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:ring_groups, [:tenant_id, :name])
    create unique_index(:ring_groups, [:tenant_id, :number], where: "number IS NOT NULL")
    RLS.enable("ring_groups")
  end
end
