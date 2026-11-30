defmodule QPBX.Repo.Migrations.SipMessagesFromUser do
  @moduledoc "A device's registration history (4-11): each message's From user, indexed."
  use Ecto.Migration

  def change do
    alter table(:sip_messages) do
      add :from_user, :string
    end

    create index(:sip_messages, [:tenant_id, :from_user, :at])
  end
end
