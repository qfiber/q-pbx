defmodule QPBX.Repo.Migrations.ExtensionAnnounce do
  use Ecto.Migration

  # A tenant prompt played to the called party of the extension's outside calls before they
  # are connected (#29). No foreign key: prompts are Telephony's; a deleted one plays nothing.
  def change do
    alter table(:extensions) do
      add :announce_prompt_id, :binary_id
    end
  end
end
