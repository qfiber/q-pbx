defmodule QPBX.Repo.Migrations.DateStyleAndImportLimits do
  @moduledoc "How dates and times look (#73): the platform's, a company's own; the sizes of imports (#71)."
  use Ecto.Migration

  def change do
    alter table(:platform_settings) do
      add :date_format, :string, null: false, default: "dmy"
      add :clock, :string, null: false, default: "24"
    end

    # Empty: the platform's.
    alter table(:tenants) do
      add :date_format, :string
      add :clock, :string
    end

    alter table(:platform_limits) do
      add :csv_upload_mb, :integer, null: false, default: 2
      add :csv_rows, :integer, null: false, default: 2000
      add :backup_upload_mb, :integer, null: false, default: 200
    end
  end
end
