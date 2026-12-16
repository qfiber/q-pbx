defmodule QPBX.Repo.Migrations.CountrySpecialNumbers do
  use Ecto.Migration

  # Special numbers of the countries other than the platform's own (#70). Companies there had the
  # platform's list: it is kept as their country's, so an upgrade changes nothing.
  def up do
    create table(:country_special_numbers, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :country_code, :string, null: false
      add :numbers, {:array, :string}, null: false, default: []
      timestamps(type: :utc_datetime)
    end

    create unique_index(:country_special_numbers, [:country_code])

    execute """
    INSERT INTO country_special_numbers (id, country_code, numbers, inserted_at, updated_at)
    SELECT gen_random_uuid(), c.country_code, p.special_numbers, now(), now()
    FROM (SELECT DISTINCT country_code FROM number_rules WHERE tenant_id IS NOT NULL) c,
         number_rules p
    WHERE p.tenant_id IS NULL AND p.country_code <> c.country_code AND p.special_numbers <> '{}'
    """
  end

  def down, do: drop(table(:country_special_numbers))
end
