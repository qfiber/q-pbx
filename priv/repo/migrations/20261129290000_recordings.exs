defmodule QPBX.Repo.Migrations.Recordings do
  @moduledoc "Call recordings: the stored file and what call it belongs to (4-7)."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:recordings, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      # The call's id (its caller's channel), as in call records and call.* events.
      add :call_id, :binary_id, null: false
      add :file_key, :string, null: false
      add :format, :string, null: false
      add :size, :bigint, null: false
      add :duration, :integer, null: false, default: 0
      add :direction, :string
      add :from, :string
      add :to, :string
      # Extensions on the call (who may see it besides admins).
      add :extension_ids, {:array, :binary_id}, null: false, default: []
      add :started_at, :utc_datetime, null: false
      timestamps(type: :utc_datetime)
    end

    create index(:recordings, [:tenant_id, :started_at])
    create index(:recordings, [:call_id])
    RLS.enable("recordings")
  end
end
