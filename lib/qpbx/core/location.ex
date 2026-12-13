defmodule QPBX.Core.Location do
  @moduledoc """
  A place a company's phones are, for emergency calls (`QPBX.Core.Locations`, #58): a name, a
  civic address in the fields of RFC 4119 and 5139, optional coordinates, a call-back number (one
  of the company's numbers), and office networks: a device registering from one of them is here.
  One location per company may be its default.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.IP

  @address ~w(country region county city district street house_number house_suffix floor room
              postcode extra)a

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "locations" do
    field :tenant_id, :binary_id
    field :name, :string
    field :is_default, :boolean, default: false
    for f <- @address, do: field(f, :string)
    field :latitude, :float
    field :longitude, :float
    field :callback_number, :string
    field :networks, {:array, :string}, default: []
    timestamps(type: :utc_datetime)
  end

  @doc "The civic address fields, in the order RFC 5139 lists them."
  def address_fields, do: @address

  def changeset(l, attrs) do
    l
    |> cast(
      attrs,
      [:name, :is_default, :latitude, :longitude, :callback_number, :networks | @address],
      empty_values: [""]
    )
    |> update_change(:country, &String.upcase/1)
    |> validate_required([:name, :country])
    |> validate_length(:name, max: 80)
    |> validate_format(:country, ~r/\A[A-Z]{2}\z/,
      message: "is a two-letter country code, e.g. IL"
    )
    |> then(fn cs ->
      Enum.reduce(@address -- [:country], cs, &validate_length(&2, &1, max: 120))
    end)
    |> validate_number(:latitude, greater_than_or_equal_to: -90, less_than_or_equal_to: 90)
    |> validate_number(:longitude, greater_than_or_equal_to: -180, less_than_or_equal_to: 180)
    |> both_or_neither()
    |> networks()
    |> unique_constraint(:name, name: :locations_tenant_id_name_index)
  end

  defp both_or_neither(cs) do
    case {get_field(cs, :latitude), get_field(cs, :longitude)} do
      {nil, nil} -> cs
      {_, nil} -> add_error(cs, :longitude, "is needed with a latitude")
      {nil, _} -> add_error(cs, :latitude, "is needed with a longitude")
      _ -> cs
    end
  end

  defp networks(cs) do
    case get_change(cs, :networks) do
      nil -> cs
      list -> cs |> parsed_networks(list) |> validate_length(:networks, max: 50)
    end
  end

  defp parsed_networks(cs, list) do
    parsed = for n <- list, n = String.trim(n), n != "", do: {n, IP.parse_cidr(n)}

    case for({n, :error} <- parsed, do: n) do
      [] ->
        put_change(cs, :networks, Enum.uniq(for {_, {:ok, c, _, _}} <- parsed, do: c))

      bad ->
        add_error(cs, :networks, "%{list} is not an address or prefix",
          list: Enum.join(bad, ", ")
        )
    end
  end

  @doc "The address on one line: street and number, city and postcode, country."
  def one_line(l) do
    [[l.street, l.house_number, l.house_suffix], [l.city, l.postcode], [l.country]]
    |> Enum.map(fn part -> part |> Enum.reject(&is_nil/1) |> Enum.join(" ") end)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(", ")
  end

  @doc "Whether the address tuple `ip` is in one of the location's networks."
  def covers?(%__MODULE__{networks: nets}, ip), do: Enum.any?(nets, &IP.in_cidr?(ip, &1))
end
