defmodule QPBX.Repo.Migrations.EmailTemplates do
  @moduledoc "Emails a platform admin has reworded (subject and text per kind and language)."
  use Ecto.Migration

  def change do
    create table(:email_templates, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :kind, :string, null: false
      add :locale, :string, null: false
      add :subject, :string, null: false
      add :body, :text, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:email_templates, [:kind, :locale])
  end
end
