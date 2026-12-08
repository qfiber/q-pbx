defmodule QPBX.Repo.Migrations.Queues do
  @moduledoc """
  Call queues (#34): the queue (Core) and one row per caller who waited in one (Telephony's
  `queue_calls`, for the wait and abandon figures).
  """
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:queues, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      # Callable from phones like an extension (optional).
      add :number, :string
      add :strategy, :string, null: false, default: "longest_idle"
      # The agents: extensions, in order (round robin follows it).
      add :members, :map, null: false, default: "[]"
      # How long one agent (or all, ring all) rings before the queue tries again.
      add :ring_seconds, :integer, null: false, default: 15
      # The longest a caller waits before the overflow destination; null: no limit.
      add :max_wait_seconds, :integer, default: 300
      # An agent's rest after a queue call before the next one.
      add :wrapup_seconds, :integer, null: false, default: 10
      add :overflow_type, :string
      add :overflow_id, :binary_id
      add :overflow_number, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:queues, [:tenant_id, :name])
    create unique_index(:queues, [:tenant_id, :number], where: "number IS NOT NULL")
    RLS.enable("queues")

    create table(:queue_calls, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      # Not a foreign key: the figures outlive a deleted queue.
      add :queue_id, :binary_id, null: false
      add :call_uuid, :binary_id, null: false
      add :caller_number, :string
      add :joined_at, :utc_datetime_usec, null: false
      add :left_at, :utc_datetime_usec, null: false
      # answered, abandoned (the caller hung up), overflow (waited too long), failed.
      add :outcome, :string, null: false
      add :agent_extension_id, :binary_id
    end

    create index(:queue_calls, [:tenant_id, :queue_id, :joined_at])
    RLS.enable("queue_calls")
  end
end
