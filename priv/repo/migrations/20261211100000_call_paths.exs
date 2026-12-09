defmodule QPBX.Repo.Migrations.CallPaths do
  @moduledoc "The path each call took (#21): its steps in order, one row a call."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:call_paths, primary_key: false) do
      # The call's id in `cdrs` (its a-leg's call_uuid).
      add :call_uuid, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :steps, {:array, :map}, null: false
      add :inserted_at, :utc_datetime, null: false
    end

    create index(:call_paths, [:tenant_id])
    RLS.enable("call_paths")
  end
end
