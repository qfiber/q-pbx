defmodule QPBX.Repo.Migrations.DialRules do
  @moduledoc "Who can call what (4-9): permission groups and allow or block rules."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:dial_groups, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      # An extension is in at most one group (QPBX.Core.DialRules keeps it so).
      add :extension_ids, {:array, :binary_id}, null: false, default: []
      timestamps(type: :utc_datetime)
    end

    create unique_index(:dial_groups, [:tenant_id, :name])

    create table(:dial_rules, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      # "tenant" (everyone; target_id nil), "group" or "extension".
      add :target_type, :string, null: false
      add :target_id, :binary_id
      # As typed, separators removed (QPBX.Core.DialPattern.normalize/1).
      add :pattern, :string, null: false
      # "allow" or "block".
      add :action, :string, null: false
      add :name, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:dial_rules, [:tenant_id, :target_type, :target_id, :pattern],
             nulls_distinct: false
           )

    alter table(:cdrs) do
      # Why a call ended as it did, when Q-PBX decided it (a dial rule that blocked it).
      add :note, :string
    end

    RLS.enable("dial_groups")
    RLS.enable("dial_rules")
  end
end
