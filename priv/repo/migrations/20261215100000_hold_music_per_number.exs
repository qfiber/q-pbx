defmodule QPBX.Repo.Migrations.HoldMusicPerNumber do
  @moduledoc "Hold music per queue and per number (#49): one of the tenant's prompts, over the company's."
  use Ecto.Migration

  def change do
    # No foreign key: prompts are Telephony's; a removed one falls back to the company's music.
    alter table(:queues), do: add(:hold_prompt_id, :binary_id)
    alter table(:dids), do: add(:hold_prompt_id, :binary_id)
  end
end
