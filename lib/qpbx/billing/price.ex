defmodule QPBX.Billing.Price do
  @moduledoc """
  A plan's prices, before tax, in the platform's currency: a month, what it includes, and what is
  over that. `minute_prices`: the price of a minute per destination class (decimal strings; none:
  free); `included_classes`: the classes whose calls use the included minutes first.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @max Decimal.new(10_000_000)

  @primary_key false
  schema "billing_prices" do
    field :plan_id, :binary_id, primary_key: true
    field :monthly, :decimal
    field :included_extensions, :integer, default: 0
    field :extension_price, :decimal, default: Decimal.new(0)
    field :included_minutes, :integer, default: 0
    field :included_classes, {:array, :string}, default: []
    field :minute_prices, :map, default: %{}
    timestamps(type: :utc_datetime)
  end

  @type t :: %__MODULE__{}

  @doc "`classes`: the keys of the platform's destination classes."
  def changeset(price, attrs, classes) do
    price
    |> cast(attrs, [
      :monthly,
      :included_extensions,
      :extension_price,
      :included_minutes,
      :included_classes,
      :minute_prices
    ])
    |> validate_required([:monthly, :included_extensions, :extension_price, :included_minutes])
    |> validate_number(:included_extensions, greater_than_or_equal_to: 0, less_than: 1_000_000)
    |> validate_number(:included_minutes, greater_than_or_equal_to: 0, less_than: 1_000_000_000)
    |> validate_change(:monthly, &price/2)
    |> validate_change(:extension_price, &price/2)
    |> update_change(:included_classes, &(&1 |> Enum.reject(fn c -> c == "" end) |> Enum.uniq()))
    |> validate_subset(:included_classes, classes)
    |> validate_change(:minute_prices, &minutes(&1, &2, classes))
    |> minutes_as_text()
  end

  defp price(field, value), do: if(price?(value), do: [], else: [{field, "is not a price"}])

  # Up to four decimals: a minute may cost less than a cent.
  defp price?(%Decimal{} = d),
    do:
      Decimal.compare(d, 0) != :lt and Decimal.compare(d, @max) == :lt and
        Decimal.equal?(d, Decimal.round(d, 4))

  defp minutes(field, prices, classes) do
    Enum.flat_map(prices, fn {class, typed} ->
      with true <- class in classes,
           {:ok, d} <- Ecto.Type.cast(:decimal, blank(typed)),
           true <- d == nil or price?(d) do
        []
      else
        _ -> [{field, {"%{name}: not a price of a known class", name: class}}]
      end
    end)
  end

  defp minutes_as_text(%{valid?: true} = cs) do
    update_change(cs, :minute_prices, fn prices ->
      for {class, typed} <- prices,
          {:ok, %Decimal{} = d} <- [Ecto.Type.cast(:decimal, blank(typed))],
          into: %{},
          do: {class, Decimal.to_string(d, :normal)}
    end)
  end

  defp minutes_as_text(cs), do: cs

  defp blank(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: String.trim(v))
  defp blank(v), do: v
end
