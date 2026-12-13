defmodule QPBX.Core.EmergencyRoute do
  @moduledoc """
  A short emergency number of a country (for example 100, 101, 102, 112) and the platform trunk
  that always carries it. `country_code` is the calling code of the companies it serves (their
  number rule's): one platform may serve several countries, each with its own numbers and
  trunks. Emergency calls skip spend and minute limits but are logged.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "emergency_routes" do
    field :number, :string
    field :country_code, :string
    field :trunk_id, :binary_id
    field :enabled, :boolean, default: true
    timestamps(type: :utc_datetime)
  end

  def changeset(route, attrs) do
    route
    |> cast(attrs, [:number, :country_code, :trunk_id, :enabled])
    |> validate_required([:number, :country_code, :trunk_id])
    |> validate_format(:number, ~r/\A\d{2,6}\z/, message: "2 to 6 digits")
    |> validate_format(:country_code, ~r/\A[1-9]\d{0,2}\z/, message: "1 to 3 digits, e.g. 972")
    |> unique_constraint(:number, name: :emergency_routes_country_code_number_index)
    |> foreign_key_constraint(:trunk_id)
  end
end
