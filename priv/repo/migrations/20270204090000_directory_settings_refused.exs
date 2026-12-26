defmodule QPBX.Repo.Migrations.DirectorySettingsRefused do
  @moduledoc "On a cell (#9): whether the last copy of the directory's settings was refused by the check."
  use Ecto.Migration

  def change,
    do:
      alter(table(:directory_membership),
        do: add(:settings_refused, :boolean, null: false, default: false)
      )
end
