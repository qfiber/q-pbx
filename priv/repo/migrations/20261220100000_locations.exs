defmodule QPBX.Repo.Migrations.Locations do
  @moduledoc """
  Where phones are, for emergency calls (#58): a company's locations (a civic address, optional
  coordinates, a call-back number, office networks), one of them its default; a location on an
  extension and on a device, and the one a device's registration address puts it in.
  """
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:locations, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :is_default, :boolean, null: false, default: false
      # Civic address, RFC 4119 and 5139 fields.
      add :country, :string, null: false
      add :region, :string
      add :county, :string
      add :city, :string
      add :district, :string
      add :street, :string
      add :house_number, :string
      add :house_suffix, :string
      add :floor, :string
      add :room, :string
      add :postcode, :string
      add :extra, :string
      add :latitude, :float
      add :longitude, :float
      add :callback_number, :string
      # Addresses and prefixes (canonical text): a device registering from one is here.
      add :networks, {:array, :string}, null: false, default: []
      timestamps(type: :utc_datetime)
    end

    create unique_index(:locations, [:tenant_id, :name])

    create unique_index(:locations, [:tenant_id],
             where: "is_default",
             name: :locations_one_default
           )

    RLS.enable("locations")

    alter table(:extensions) do
      add :location_id, references(:locations, type: :binary_id, on_delete: :nilify_all)
    end

    alter table(:devices) do
      add :location_id, references(:locations, type: :binary_id, on_delete: :nilify_all)
      # Set from the address it registered from (an office network), nil when none matches.
      add :network_location_id, references(:locations, type: :binary_id, on_delete: :nilify_all)
    end
  end
end
