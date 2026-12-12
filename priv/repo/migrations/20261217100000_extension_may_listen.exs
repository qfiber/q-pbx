defmodule QPBX.Repo.Migrations.ExtensionMayListen do
  @moduledoc "Listen, whisper and barge-in (#51): which extensions may join others' calls."
  use Ecto.Migration

  def change do
    alter table(:extensions) do
      add :may_listen, :boolean, null: false, default: false
    end
  end
end
