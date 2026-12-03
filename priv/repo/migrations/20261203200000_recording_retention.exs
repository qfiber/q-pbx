defmodule QPBX.Repo.Migrations.RecordingRetention do
  use Ecto.Migration

  # How long recordings are kept: the plan's maximum (a limit, overridable per tenant by the
  # platform) and the tenant's own choice within it. Empty: no time limit.
  def change do
    alter table(:plans), do: add(:recording_retention_days, :integer)
    alter table(:tenants), do: add(:recording_retention_days, :integer)
  end
end
