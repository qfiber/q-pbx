defmodule QPBX.Repo.Migrations.Ivrs do
  @moduledoc "IVR menus: a prompt, digit options, timeout and invalid-entry handling (4-4)."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:ivrs, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      # The greeting: one of the tenant's prompts, or a system prompt's path.
      add :prompt_id, :binary_id
      add :system_prompt, :string
      add :timeout_seconds, :integer, null: false, default: 5
      add :attempts, :integer, null: false, default: 3
      # Callers may type an extension's number.
      add :direct_dial, :boolean, null: false, default: false
      # [%{key: "0".."9" | "*" | "#", type, id, number}]
      add :options, :map, null: false, default: fragment("'[]'::jsonb")
      add :timeout_type, :string
      add :timeout_id, :binary_id
      add :timeout_number, :string
      add :invalid_type, :string
      add :invalid_id, :binary_id
      add :invalid_number, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:ivrs, [:tenant_id, :name])
    RLS.enable("ivrs")
  end
end
