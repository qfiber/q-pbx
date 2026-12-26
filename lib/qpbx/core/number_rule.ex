defmodule QPBX.Core.NumberRule do
  @moduledoc """
  How people dial and see numbers: country code, national (trunk) prefix, international
  prefixes, an optional default area code for short local numbers, and the ring tone callers
  hear. One platform row (no tenant) is the default; a tenant may override it. Until the
  platform sets its own there is none, and no company can be created.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.Countries

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "number_rules" do
    field :tenant_id, :binary_id
    field :country_code, :string
    field :national_prefix, :string, default: "0"
    field :international_prefixes, {:array, :string}, default: ["00"]
    field :area_code, :string
    # Sent to the carrier as dialled, not made E.164 (QPBX.Core.Numbers.special?/2).
    field :special_numbers, {:array, :string}, default: []
    # The country whose ring tone callers hear; empty: the country code's.
    field :ring_tone, :string
    # In a cell, a copy of its directory's (QPBX.Core.SharedSettings).
    field :from_directory, :boolean, default: false
    timestamps(type: :utc_datetime)
  end

  def changeset(rule, attrs) do
    rule
    |> cast(attrs, [
      :country_code,
      :national_prefix,
      :international_prefixes,
      :area_code,
      :special_numbers,
      :ring_tone
    ])
    |> validate_required([:country_code])
    |> validate_country_code()
    |> validate_format(:national_prefix, ~r/\A\d{0,2}\z/)
    |> validate_format(:area_code, ~r/\A[1-9]\d{0,4}\z/,
      message: "digits without the national prefix, e.g. 2"
    )
    |> validate_inclusion(:ring_tone, Countries.with_tone())
    |> validate_length(:international_prefixes, min: 1)
    |> validate_change(:international_prefixes, fn _, l ->
      if Enum.all?(l, &Regex.match?(~r/\A\d{2,4}\z/, &1)),
        do: [],
        else: [international_prefixes: "2 to 4 digits each"]
    end)
    |> validate_special(:special_numbers)
    |> unique_constraint(:tenant_id)
  end

  @doc "A country's calling code, without the +."
  def validate_country_code(cs),
    do:
      validate_format(cs, :country_code, ~r/\A[1-9]\d{0,2}\z/, message: "1 to 3 digits, e.g. 44")

  @doc "Patterns of special numbers."
  def validate_special(cs, field) do
    validate_change(cs, field, fn _, l ->
      if Enum.all?(l, &Regex.match?(~r/\A[0-9*#X]{2,20}\z/, &1)),
        do: [],
        else: [{field, "digits, X for any digit, * and #; 2 to 20 each"}]
    end)
  end
end
