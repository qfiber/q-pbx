defmodule QPBX.Repo.Migrations.DialRuleTimesPins do
  @moduledoc "A dial rule held only in a time condition's open hours, and PINs it asks for (#88)."
  use Ecto.Migration

  def change do
    alter table(:dial_rules) do
      add :time_condition_id, references(:time_conditions, type: :binary_id, on_delete: :restrict)
      add :pins, {:array, :map}, null: false, default: []
    end

    create index(:dial_rules, [:time_condition_id])
  end
end
