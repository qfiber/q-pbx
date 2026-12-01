defmodule QPBX.Repo.Migrations.TenantPush do
  @moduledoc """
  Mobile wake-up as the FreePBX Meow Push module does it (4-17): each tenant's own relay token
  (made for its SIP domain), its wait and ringback; the extensions to wake. The platform keeps
  only the gateway's address.
  """
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:push_settings, primary_key: false) do
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :push_token, :binary
      # The gateway host the token was saved for: it goes to no other.
      add :push_token_host, :string
      add :wait_seconds, :integer, null: false, default: 10
      add :ringback, :boolean, null: false, default: true
      timestamps(type: :utc_datetime)
    end

    RLS.enable("push_settings")

    alter table(:extensions) do
      add :push_wake, :boolean, null: false, default: false
    end

    alter table(:platform_settings) do
      remove :push_token, :binary
    end
  end
end
