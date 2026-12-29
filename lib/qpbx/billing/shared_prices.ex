defmodule QPBX.Billing.SharedPrices do
  @moduledoc """
  The plans' prices as a directory copies them to its cells (`QPBX.Core.SharedSettings`). Refused when a
  company here would no longer be billed as it is: in another currency, or on a plan of the cell's own
  that loses its price.
  """
  import Ecto.Query
  alias QPBX.Billing.{Day, Price}
  alias QPBX.Core
  alias QPBX.Core.SharedSettings
  alias QPBX.Repo

  @compared ~w(monthly included_extensions extension_price included_minutes included_classes minute_prices)a

  @doc "Every plan's prices; a class deleted since has none."
  @spec export() :: SharedSettings.content()
  def export do
    classes = classes()

    prices =
      for p <- SharedSettings.rows(Price, [:plan_id]) do
        %{
          p
          | minute_prices: Map.take(p.minute_prices, classes),
            included_classes: Enum.filter(p.included_classes, &(&1 in classes))
        }
      end

    %{"prices" => prices}
  end

  @doc "Plans with a price whose days are not billed for good yet: this month's and last month's."
  @spec billed_plans() :: [String.t()]
  def billed_plans, do: Repo.all(from d in billed(), distinct: true, select: d.plan_id)

  @doc "Resellers of such days."
  @spec billed_resellers() :: [String.t()]
  def billed_resellers do
    Repo.all(
      from d in billed(),
        where: not is_nil(d.reseller_id),
        distinct: true,
        select: d.reseller_id
    )
  end

  defp billed do
    since =
      Date.utc_today() |> Date.beginning_of_month() |> Date.add(-1) |> Date.beginning_of_month()

    from d in Day, join: p in Price, on: p.plan_id == d.plan_id, where: d.day >= ^since
  end

  @doc """
  Writes the directory's prices, in the caller's transaction and after Core's part: `{:ok, changed}`,
  `{:error, text}`, or `{:refused, text}` for a company's sake. `own`: the ids of the plans that were the cell's own before it, `was`: the currency.
  """
  @spec put(SharedSettings.content(), [String.t()], String.t() | nil) ::
          {:ok, SharedSettings.content()} | {:error | :refused, String.t()}
  def put(content, own, was) do
    plans = Core.list_plans()
    names = for %{id: id, name: name} <- plans, id in own, into: %{}, do: {id, name}
    before = prices(Map.keys(names))
    theirs = for %{from_directory: true, id: id} <- plans, do: id

    with :ok <-
           same_currency(before, names, was, content["platform_settings"]["billing_currency"]),
         {:ok, changed} <-
           SharedSettings.changed(&export/0, fn -> write(content["prices"], theirs) end),
         :ok <- same_prices(before, names),
         do: {:ok, changed}
  end

  # Also while the directory has no price yet: its currency comes with the first.
  defp same_currency(before, names, was, there) do
    if before == %{} or was == nil or there in [nil, was],
      do: :ok,
      else:
        {:refused,
         "the billing currency is #{was} here, for plans with prices (#{of(before, names)}), " <>
           "and #{there} on the directory: choose #{was} there"}
  end

  defp same_prices(before, names) do
    now = prices(Map.keys(before))

    case Map.reject(before, fn {id, price} -> now[id] == price end) do
      other when other == %{} ->
        :ok

      other ->
        {:refused,
         "plans with another price here than on the directory, or none there: #{of(other, names)}"}
    end
  end

  defp of(prices, names), do: Enum.map_join(prices, ", ", fn {id, _} -> names[id] end)

  defp prices(ids) do
    for p <- Repo.all(from p in Price, where: p.plan_id in ^ids), into: %{} do
      {p.plan_id, p |> Map.take(@compared) |> Map.new(&plain/1)}
    end
  end

  # 10 and 10.00 are one price.
  defp plain({k, %Decimal{} = v}), do: {k, Decimal.normalize(v)}
  defp plain({k, %{} = map}), do: {k, Map.new(map, &plain/1)}
  defp plain(field), do: field

  defp write(nil, _theirs), do: :ok

  defp write(rows, theirs) do
    classes = classes()
    changeset = &Price.changeset(&1, &2, classes)

    with true <-
           (is_list(rows) and Enum.all?(rows, &(is_map(&1) and &1["plan_id"] in theirs))) ||
             {:error, "billing_prices: not of the directory's plans"} do
      priced = Enum.map(rows, & &1["plan_id"])
      Repo.delete_all(from p in Price, where: p.plan_id in ^(theirs -- priced))
      SharedSettings.write(Price, [:plan_id], rows, changeset, &%Price{plan_id: &1["plan_id"]})
    end
  end

  defp classes, do: Enum.map(Core.list_destination_classes(), & &1.key)
end
