defmodule QPBX.Repo.Migrations.EmergencyCallbacks do
  @moduledoc "Emergency call-backs (#57): the extension that called, by the number it showed."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:emergency_callbacks, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false

      add :extension_id, references(:extensions, type: :binary_id, on_delete: :delete_all),
        null: false

      # The company's number the emergency call showed (E.164), and until when a call to it
      # rings that extension first.
      add :number, :string, null: false
      add :until, :utc_datetime, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:emergency_callbacks, [:tenant_id, :number])
    RLS.enable("emergency_callbacks")
  end
end
