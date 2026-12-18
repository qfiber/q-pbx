defmodule QPBX.Repo.Migrations.OutsideRingAndProvisioningLimit do
  @moduledoc "How long an outside number rings (a company's); phone settings files one address may fetch."
  use Ecto.Migration

  def change do
    alter table(:call_settings) do
      add :outside_ring_seconds, :integer, null: false, default: 60
    end

    alter table(:platform_limits) do
      add :provisioning_requests_per_minute, :integer, null: false, default: 30
    end
  end
end
