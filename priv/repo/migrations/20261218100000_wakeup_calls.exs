defmodule QPBX.Repo.Migrations.WakeupCalls do
  @moduledoc "Wake-up calls (#52): the system calls an extension at a set time, once or daily."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:wakeup_calls, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false

      add :extension_id, references(:extensions, type: :binary_id, on_delete: :delete_all),
        null: false

      # The company's local time of day; every day or once.
      add :at, :time, null: false
      add :daily, :boolean, null: false, default: false
      # The next call (nil: nothing more to place), the tries of this wake-up so far, and the
      # attempt ringing now (nil: none).
      add :next_at, :utc_datetime
      add :tries, :integer, null: false, default: 0
      add :calling_at, :utc_datetime
      # How the last wake-up ended: confirmed, snoozed or failed.
      add :last_result, :string
      add :last_at, :utc_datetime
      timestamps(type: :utc_datetime)
    end

    create unique_index(:wakeup_calls, [:extension_id])
    create index(:wakeup_calls, [:tenant_id])
    create index(:wakeup_calls, [:next_at])
    RLS.enable("wakeup_calls")
  end
end
