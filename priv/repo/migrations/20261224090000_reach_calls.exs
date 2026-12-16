defmodule QPBX.Repo.Migrations.ReachCalls do
  use Ecto.Migration
  alias QPBX.Repo.RLS

  # Calls the company's own software asks for (#43): who, which menu, and what came of it.
  def change do
    create table(:reach_calls, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :number, :string, null: false
      # A menu removed later: its calls stay.
      add :ivr_id, references(:ivrs, type: :binary_id, on_delete: :nilify_all)
      add :from_number, :string
      # One of the tenant's prompts (QPBX.Telephony); a removed one leaves the menu's greeting.
      add :prompt_id, :binary_id
      add :ring_seconds, :integer, null: false
      add :external_id, :string
      add :status, :string, null: false, default: "waiting"
      add :outcome, :string
      add :reason, :string
      add :keys, {:array, :map}, null: false, default: []
      add :call_id, :binary_id
      add :placed_at, :utc_datetime
      add :answered_at, :utc_datetime
      add :ended_at, :utc_datetime
      timestamps(type: :utc_datetime_usec)
    end

    create index(:reach_calls, [:tenant_id, :inserted_at])
    create index(:reach_calls, [:ivr_id])

    # The company's own reference: one call at a time for each.
    create unique_index(:reach_calls, [:tenant_id, :external_id], where: "status <> 'done'")

    RLS.enable(:reach_calls)
  end
end
