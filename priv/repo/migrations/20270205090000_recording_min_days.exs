defmodule QPBX.Repo.Migrations.RecordingMinDays do
  use Ecto.Migration

  # The days a company's recordings are kept at least (nil: none), and how full their storage is
  # when its admins and the platform are told.
  def change do
    alter table(:tenants), do: add(:recording_min_days, :integer)

    alter table(:platform_limits),
      do: add(:recording_storage_percent, :integer, null: false, default: 80)
  end
end
