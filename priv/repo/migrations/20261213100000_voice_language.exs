defmodule QPBX.Repo.Migrations.VoiceLanguage do
  @moduledoc "The language a company's callers hear, apart from its portal's; null: the same."
  use Ecto.Migration

  def change do
    alter table(:tenants) do
      add :voice_language, :string
    end
  end
end
