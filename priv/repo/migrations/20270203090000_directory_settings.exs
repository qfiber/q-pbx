defmodule QPBX.Repo.Migrations.DirectorySettings do
  @moduledoc """
  On a cell (#9): which of the platform's rows are copies of its directory's, and how the last
  copying went; on the directory: why a cell refused it.
  """
  use Ecto.Migration

  def change do
    for t <- ~w(plans number_rules destination_classes number_classes country_special_numbers
                email_templates)a do
      alter table(t), do: add(:from_directory, :boolean, null: false, default: false)
    end

    alter table(:directory_membership) do
      add :settings_version, :string
      add :settings_at, :utc_datetime
      add :settings_error, :text
      add :settings_error_at, :utc_datetime
    end

    alter table(:directory_cells), do: add(:settings_error, :text)
  end
end
