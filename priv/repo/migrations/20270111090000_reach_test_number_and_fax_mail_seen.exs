defmodule QPBX.Repo.Migrations.ReachTestNumberAndFaxMailSeen do
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    alter table(:reach_settings) do
      # The one outside number a test call may ring.
      add :test_number, :string
    end

    # Which emails became which faxes, as hashes: outlives the fax, whose retention may be a day.
    create table(:fax_mail_seen, primary_key: false) do
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :key, :string, primary_key: true
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:fax_mail_seen, [:inserted_at])

    execute(
      """
      INSERT INTO fax_mail_seen (tenant_id, key, inserted_at)
      SELECT tenant_id,
             encode(sha256(convert_to(message_key || ':' || remote_number, 'UTF8')), 'hex'),
             received_at
      FROM faxes
      WHERE message_key IS NOT NULL AND received_at > now() - interval '11 days'
      ON CONFLICT DO NOTHING
      """,
      ""
    )

    RLS.enable(:fax_mail_seen)
  end
end
