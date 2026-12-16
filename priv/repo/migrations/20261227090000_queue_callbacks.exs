defmodule QPBX.Repo.Migrations.QueueCallbacks do
  use Ecto.Migration

  # Queue callback (#53): each queue's settings, and the callback a caller asked for on the row of
  # their wait (outcome callback_requested).
  def change do
    alter table(:queues) do
      add :callback_enabled, :boolean, null: false, default: false
      # Offered after this wait; the key that asks for it; whether another number may be typed.
      add :callback_after_seconds, :integer, null: false, default: 60
      add :callback_key, :string, null: false, default: "1"
      add :callback_other_number, :boolean, null: false, default: false
      # The call back: how long it rings, how many tries, the minutes between them, and the hours
      # after which it is given up.
      add :callback_ring_seconds, :integer, null: false, default: 30
      add :callback_tries, :integer, null: false, default: 3
      add :callback_retry_minutes, :integer, null: false, default: 5
      add :callback_max_hours, :integer, null: false, default: 24
    end

    alter table(:queue_calls) do
      # waiting, answered or failed.
      add :callback_status, :string
      add :callback_number, :string
      # The company's number shown on the call back: the one that was called.
      add :callback_from, :string
      add :callback_requested_at, :utc_datetime_usec
      add :callback_tried, :integer, null: false, default: 0
      add :callback_next_at, :utc_datetime_usec
      # Why it failed.
      add :callback_reason, :string
      add :callback_call_uuid, :binary_id
    end

    # One callback to a number at a time in each queue.
    create unique_index(:queue_calls, [:queue_id, :callback_number],
             where: "callback_status = 'waiting'",
             name: :queue_calls_waiting_callback_index
           )
  end
end
