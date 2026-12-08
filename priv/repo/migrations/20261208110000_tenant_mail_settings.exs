defmodule QPBX.Repo.Migrations.TenantMailSettings do
  @moduledoc "A tenant's own outgoing email server (#17); the plan's `smtp` feature turns it on."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:tenant_mail_settings, primary_key: false) do
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :smtp_host, :string
      add :smtp_port, :integer
      add :smtp_username, :string
      add :smtp_password, :binary
      add :mail_from, :string
      timestamps(type: :utc_datetime)
    end

    RLS.enable("tenant_mail_settings")
  end
end
