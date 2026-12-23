defmodule QPBX.Billing.Charges do
  @moduledoc """
  A company's lines for a month from its days (`QPBX.Billing.Day`), `docs/BILLING.md`. Pure.
  Each plan it was on is charged for its own days: the price and the included minutes by the day,
  extensions at their highest.
  """
  alias QPBX.Billing.Day
  alias QPBX.Billing.Statement.Line

  # Currencies without two decimals (ISO 4217).
  @decimals Map.merge(
              Map.new(
                ~w(BIF CLP DJF GNF ISK JPY KMF KRW PYG RWF UGX VND VUV XAF XOF XPF),
                &{&1, 0}
              ),
              Map.new(~w(BHD IQD JOD KWD LYD OMR TND), &{&1, 3})
            )

  @doc "`plans`: `%{plan_id => {name, %Price{}}}`; a plan not in it is not billed."
  @spec lines([Day.t()], map, String.t()) :: [Line.t()]
  def lines([], _plans, _currency), do: []

  def lines([%Day{day: day} | _] = days, plans, currency) do
    month_days = Date.days_in_month(day)

    for {id, days} <- days |> Enum.sort_by(& &1.day, Date) |> by_plan(),
        {name, price} <- List.wrap(plans[id]),
        line <- plan(days, price, month_days) ++ minutes(days, price, month_days),
        line = %{line | plan: name, amount: round_to(line.amount, currency)},
        Decimal.positive?(line.amount),
        do: line
  end

  @doc "An amount in the currency's smallest unit."
  def round_to(amount, currency), do: Decimal.round(amount, Map.get(@decimals, currency, 2))

  # In the order the plans were first used.
  defp by_plan(days) do
    grouped = Enum.group_by(days, & &1.plan_id)
    for id <- days |> Enum.map(& &1.plan_id) |> Enum.uniq(), do: {id, grouped[id]}
  end

  defp plan(days, price, month_days) do
    case Enum.reject(days, & &1.suspended) do
      [] ->
        []

      active ->
        n = length(active)
        most = active |> Enum.map(& &1.extensions) |> Enum.max()
        by_day = &(&1 |> Decimal.mult(n) |> Decimal.div(month_days))
        line = %Line{days: n, month_days: month_days}
        more = max(most - price.included_extensions, 0)

        [
          %{
            line
            | kind: "plan",
              quantity: 1,
              price: price.monthly,
              amount: by_day.(price.monthly)
          },
          %{
            line
            | kind: "extensions",
              used: most,
              quantity: more,
              price: price.extension_price,
              amount: price.extension_price |> Decimal.mult(more) |> by_day.()
          }
        ]
    end
  end

  # Whole minutes per class. The included ones go to the dearest ticked class first: the order
  # that costs the customer least.
  defp minutes(days, price, month_days) do
    # A day suspended after some calls still has its share of the included minutes.
    counted = Enum.count(days, &(not &1.suspended or talk(&1) > 0))
    included = ceil_div(price.included_minutes * counted, month_days)

    used =
      days
      |> Enum.flat_map(& &1.seconds)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Map.new(fn {class, seconds} -> {class, seconds |> Enum.sum() |> ceil_div(60)} end)

    price.minute_prices
    |> Enum.map(fn {class, text} -> {class, Decimal.new(text)} end)
    |> Enum.sort_by(fn {class, _} -> class end)
    |> Enum.sort_by(&elem(&1, 1), {:desc, Decimal})
    |> Enum.map_reduce(included, fn {class, each}, left ->
      n = Map.get(used, class, 0)
      free = if class in price.included_classes, do: min(n, left), else: 0

      {%Line{
         kind: "minutes",
         class: class,
         used: n,
         quantity: n - free,
         price: each,
         amount: Decimal.mult(each, n - free)
       }, left - free}
    end)
    |> elem(0)
  end

  defp talk(day), do: day.seconds |> Map.values() |> Enum.sum()
  defp ceil_div(a, b), do: div(a + b - 1, b)
end
