defmodule QPBX.Repo.Migrations.Directory do
  @moduledoc """
  The directory (#9, G-1): on the directory its cells and its certificate authority, on a cell
  its membership. Empty everywhere else.
  """
  use Ecto.Migration

  def change do
    create table(:directory_cells, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :name, :string, null: false
      add :address, :text, null: false
      add :token_hash, :binary
      add :token_expires_at, :utc_datetime
      add :fingerprint, :string
      add :joined_at, :utc_datetime
      add :last_seen_at, :utc_datetime
      timestamps(type: :utc_datetime)
    end

    create unique_index(:directory_cells, [:name])
    create unique_index(:directory_cells, [:fingerprint])

    # One row each.
    create table(:directory_authority, primary_key: false) do
      add :id, :boolean, primary_key: true, default: true
      add :certificate, :binary, null: false
      add :private_key, :binary, null: false
      timestamps(type: :utc_datetime)
    end

    create table(:directory_membership, primary_key: false) do
      add :id, :boolean, primary_key: true, default: true
      add :address, :text, null: false
      add :certificate, :binary, null: false
      add :private_key, :binary, null: false
      add :authority, :binary, null: false
      add :last_success_at, :utc_datetime
      add :last_error_at, :utc_datetime
      add :last_error, :text
      timestamps(type: :utc_datetime)
    end
  end
end
