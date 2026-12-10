defmodule QPBX.Repo.Migrations.FaxByEmail do
  @moduledoc "Faxes sent by email (#20): who may send from a fax box, and one fax per message and number."
  use Ecto.Migration

  def change do
    alter table(:fax_boxes) do
      add :allowed_senders, {:array, :string}, null: false, default: []
    end

    alter table(:faxes) do
      # A hash of the email's sender and Message-ID: the same message again is not a second fax.
      add :message_key, :string
    end

    create unique_index(:faxes, [:tenant_id, :message_key, :remote_number],
             where: "message_key is not null"
           )
  end
end
