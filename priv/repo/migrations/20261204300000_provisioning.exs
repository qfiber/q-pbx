defmodule QPBX.Repo.Migrations.Provisioning do
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    # A device with a MAC: its SIP password (encrypted; its config must carry it), its own
    # password for fetching the config (encrypted), and until when it may fetch without one.
    alter table(:sip_credentials) do
      add :password, :binary
    end

    alter table(:devices) do
      add :prov_secret, :binary
      add :prov_until, :utc_datetime
    end

    # Every config fetch (QPBX.Provisioning), known MAC or not.
    create table(:provisioning_logs, primary_key: false) do
      add :id, :binary_id, primary_key: true
      # NULL: a MAC nobody registered.
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all)
      add :device_id, references(:devices, type: :binary_id, on_delete: :nilify_all)
      add :mac, :string, null: false
      add :ip, :string
      add :user_agent, :string
      add :result, :string, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:provisioning_logs, [:tenant_id, :inserted_at])
    create index(:provisioning_logs, [:device_id, :inserted_at])
    RLS.enable("provisioning_logs")
  end
end
