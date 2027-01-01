defmodule QPBX.Repo.Migrations.Moves do
  @moduledoc """
  A company moved to another cell (#10, M-2): on the directory which one goes where; in the two cells their part in
  it, and in the new one what came so far: rows as they were read, waiting for the company to be here, and files.
  """
  use Ecto.Migration

  def change do
    create table(:directory_moves, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :organization_id, :binary_id, null: false

      add :from_cell_id, references(:directory_cells, type: :binary_id, on_delete: :delete_all),
        null: false

      add :to_cell_id, references(:directory_cells, type: :binary_id, on_delete: :delete_all),
        null: false

      add :state, :string, null: false, default: "preparing"
      # What the new cell said last of how far it is.
      add :said, :map, null: false, default: %{}
      timestamps(type: :utc_datetime)
    end

    create unique_index(:directory_moves, [:organization_id], where: "state = 'preparing'")

    create table(:moves, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :organization_id, :binary_id, null: false
      add :role, :string, null: false
      add :peer, :string, null: false
      add :peer_address, :string
      add :peer_certificate, :string
      add :rows_total, :bigint, null: false, default: 0
      add :rows_done, :bigint, null: false, default: 0
      add :files_total, :bigint, null: false, default: 0
      add :files_done, :bigint, null: false, default: 0
      add :files_missing, :bigint, null: false, default: 0
      add :prepared_at, :utc_datetime
      add :error, :string
      timestamps(type: :utc_datetime)
    end

    create table(:move_rows, primary_key: false) do
      add :move_id, references(:moves, type: :binary_id, on_delete: :delete_all), null: false
      add :table_name, :string, null: false
      add :bucket, :string, null: false
      add :row, :map, null: false
      add :more, :map, null: false
    end

    create index(:move_rows, [:move_id, :table_name, :bucket])

    create table(:move_files, primary_key: false) do
      add :move_id, references(:moves, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :key, :string, primary_key: true
      add :state, :string, null: false, default: "coming"
    end

    alter table(:platform_limits) do
      add :move_mbit_per_second, :integer, null: false, default: 50
    end
  end
end
