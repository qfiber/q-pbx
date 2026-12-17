defmodule QPBX.Repo.Migrations.FaxMailGuard do
  @moduledoc "Faxes by email: the limits on our replies and the blocks of who keeps being refused."
  use Ecto.Migration

  def change do
    create table(:fax_mail_settings, primary_key: false) do
      add :id, :boolean, primary_key: true, default: true
      add :replies_per_day, :integer, null: false, default: 5
      add :refusals_per_hour, :integer, null: false, default: 20
      add :block_minutes, :integer, null: false, default: 60
      timestamps(type: :utc_datetime)
    end

    create constraint(:fax_mail_settings, :one_row, check: "id")

    execute "INSERT INTO fax_mail_settings (id, inserted_at, updated_at) VALUES (true, now(), now())",
            ""

    # What was done with the messages of the last two days, by the address that brought them.
    create table(:fax_mail_log, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :ip, :string, null: false
      add :outcome, :string, null: false
      # Who our reply went to, as replies are counted: an address, or "@domain".
      add :replied_to, :string
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create index(:fax_mail_log, [:ip, :inserted_at])
    create index(:fax_mail_log, [:replied_to, :inserted_at], where: "replied_to IS NOT NULL")
  end
end
