defmodule QPBX.Repo.Migrations.BackupSettings do
  @moduledoc "Backups set up in the portal: the target and the restic password (one row)."
  use Ecto.Migration

  def change do
    create table(:backup_settings, primary_key: false) do
      add :id, :boolean, primary_key: true, default: true
      add :type, :string, null: false
      add :s3_endpoint, :string
      add :s3_port, :integer
      add :s3_bucket, :string
      add :s3_region, :string
      add :s3_access_key, :binary
      add :s3_secret_key, :binary
      add :s3_uri_style, :string
      add :s3_ca_pem, :text
      add :sftp_host, :string
      add :sftp_port, :integer
      add :sftp_user, :string
      add :password, :binary, null: false
      add :lock_days, :integer, null: false, default: 0
      timestamps(type: :utc_datetime)
    end
  end
end
