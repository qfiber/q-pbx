defmodule QPBX.Repo.Migrations.EmergencyRouteCountry do
  use Ecto.Migration

  # Emergency routes belong to a country (#57): the calling code of the companies they serve. The
  # routes there before take the platform's number rule (Israel when it has none).
  def up do
    alter table(:emergency_routes), do: add(:country_code, :string)

    execute """
    UPDATE emergency_routes SET country_code =
      coalesce((SELECT country_code FROM number_rules WHERE tenant_id IS NULL LIMIT 1), '972')
    """

    execute "ALTER TABLE emergency_routes ALTER COLUMN country_code SET NOT NULL"
    drop unique_index(:emergency_routes, [:number])
    create unique_index(:emergency_routes, [:country_code, :number])
  end

  def down do
    drop unique_index(:emergency_routes, [:country_code, :number])
    create unique_index(:emergency_routes, [:number])
    alter table(:emergency_routes), do: remove(:country_code)
  end
end
