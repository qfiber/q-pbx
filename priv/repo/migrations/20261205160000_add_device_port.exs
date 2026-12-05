defmodule QPBX.Repo.Migrations.AddDevicePort do
  use Ecto.Migration

  # The ports of an analog adapter (HT8xx) are devices sharing its MAC, one port each; a MAC
  # stays one organization's (the exclusion constraint sees across tenants, which row-level
  # security hides from the organization adding it).
  def change do
    execute "CREATE EXTENSION IF NOT EXISTS btree_gist", ""

    alter table(:devices) do
      add :port, :smallint
    end

    drop unique_index(:devices, [:mac], where: "mac IS NOT NULL")

    create unique_index(:devices, ["mac", "coalesce(port, 0)"],
             name: :devices_mac_port_index,
             where: "mac IS NOT NULL"
           )

    create constraint(:devices, :devices_mac_one_tenant,
             exclude: ~s|gist (mac WITH =, tenant_id WITH <>) WHERE (mac IS NOT NULL)|
           )
  end
end
