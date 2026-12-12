defmodule QPBX.Repo.Migrations.Announcements do
  @moduledoc "Announcements (#48): a recording played to the caller, then the next destination."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:announcements, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      # One of the tenant's prompts (QPBX.Telephony); a removed one is skipped.
      add :prompt_id, :binary_id
      # Any key ends the recording early.
      add :skippable, :boolean, null: false, default: false
      add :next_type, :string
      add :next_id, :binary_id
      add :next_number, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:announcements, [:tenant_id, :name])
    RLS.enable("announcements")
  end
end
