defmodule QPBX.Repo.Migrations.RecordingPolicies do
  @moduledoc "When calls are recorded: a tenant's default and its extensions' and routes' own (4-7)."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:recording_policies, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      # "tenant" (target_id nil), "extension" or "route".
      add :target_type, :string, null: false
      add :target_id, :binary_id
      # "always", "never" or "on_demand".
      add :mode, :string, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:recording_policies, [:tenant_id, :target_type, :target_id],
             nulls_distinct: false
           )

    RLS.enable("recording_policies")
  end
end
