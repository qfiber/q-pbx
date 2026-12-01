defmodule QPBX.Repo.Migrations.InboundRules do
  @moduledoc "Who may call in (4-15): allow, block or send elsewhere by the caller."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:inbound_rules, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      # nil: the whole company; else one of its numbers (the rules go with it).
      add :did_id, references(:dids, type: :binary_id, on_delete: :delete_all)
      # "number" (pattern), "private" (no caller ID, withheld) or "everyone" (anyone else).
      add :match, :string, null: false
      add :pattern, :string
      # "allow", "block" or "send" (to the destination).
      add :action, :string, null: false
      add :destination_type, :string
      add :destination_id, :binary_id
      add :destination_number, :string
      add :name, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:inbound_rules, [:tenant_id, :did_id, :match, :pattern],
             nulls_distinct: false
           )

    RLS.enable("inbound_rules")
  end
end
