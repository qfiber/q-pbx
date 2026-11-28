defmodule QPBX.Repo.Migrations.IvrSoundsAndHoldMusic do
  @moduledoc "An IVR's own wrong-key message and what callers hear while connecting; hold music (4-4)."
  use Ecto.Migration

  def change do
    alter table(:ivrs) do
      add :invalid_prompt_id, :binary_id
      add :invalid_system_prompt, :string
      # While the call is connected onward: "ring" (a ring tone) or "music" (the hold music).
      add :connect_with, :string, null: false, default: "ring"
    end

    alter table(:prompts) do
      add :hold_music, :boolean, null: false, default: false
    end

    create unique_index(:prompts, [:tenant_id],
             where: "hold_music",
             name: :prompts_one_hold_music
           )
  end
end
