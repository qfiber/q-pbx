defmodule QPBX.Core.CountrySpecialNumbers do
  @moduledoc """
  Platform list: the special numbers (sent to the carrier as dialled) of a country other than the
  platform's own, whose are in its number format. They apply to the companies whose number format
  has that country code.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.NumberRule

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "country_special_numbers" do
    field :country_code, :string
    field :numbers, {:array, :string}
    # In a cell, a copy of its directory's (QPBX.Core.SharedSettings).
    field :from_directory, :boolean, default: false
    timestamps(type: :utc_datetime)
  end

  def changeset(special, attrs) do
    special
    |> cast(attrs, [:country_code, :numbers])
    |> validate_required([:country_code, :numbers])
    |> validate_length(:numbers, min: 1)
    |> NumberRule.validate_country_code()
    |> NumberRule.validate_special(:numbers)
    |> unique_constraint(:country_code)
  end
end
