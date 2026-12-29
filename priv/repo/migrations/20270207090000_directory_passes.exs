defmodule QPBX.Repo.Migrations.DirectoryPasses do
  @moduledoc "People signed in on the directory enter a cell with a one-time pass (#9, G-5)."
  use Ecto.Migration

  def change do
    create table(:directory_passes, primary_key: false) do
      add :id, :binary_id, primary_key: true
      # SHA-256 of the token; the token itself is never stored.
      add :token_hash, :binary, null: false

      add :cell_id, references(:directory_cells, type: :binary_id, on_delete: :delete_all),
        null: false

      add :account_type, :string, null: false
      add :account_id, :binary_id, null: false

      # The directory's session (user_sessions) it was given in; that row goes when the session ends.
      add :session_id, :binary_id, null: false
      add :expires_at, :utc_datetime_usec, null: false
      add :used_at, :utc_datetime_usec
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:directory_passes, [:token_hash])
    create index(:directory_passes, [:cell_id])

    # In a cell: the pass a session began with.
    alter table(:user_sessions) do
      add :directory_pass_id, :binary_id
    end

    # A directory's person may have the email of one of the cell's own: two accounts, never one.
    for table <- [:platform_admins, :reseller_admins] do
      drop unique_index(table, [:email])
      create unique_index(table, [:email], where: "NOT from_directory")
    end
  end
end
