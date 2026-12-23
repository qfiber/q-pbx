defmodule QPBX.Billing.ChargesTest do
  @moduledoc "A company's lines from its days: by the day, over what is included, rounding."
  use ExUnit.Case, async: true
  alias QPBX.Billing.{Charges, Day, Price}

  @price %Price{
    monthly: Decimal.new("30"),
    included_extensions: 5,
    extension_price: Decimal.new("3"),
    included_minutes: 300,
    included_classes: ["local", "mobile"],
    minute_prices: %{"local" => "0.01", "mobile" => "0.10", "international" => "0.5"}
  }

  # April 2027 has 30 days.
  defp days(range, attrs \\ %{}),
    do:
      for(
        n <- range,
        do:
          struct(
            %Day{
              day: Date.new!(2027, 4, n),
              plan_id: :a,
              extensions: 5,
              suspended: false,
              seconds: %{}
            },
            attrs
          )
      )

  defp lines(days, plans \\ %{a: {"A", @price}}, currency \\ "EUR"),
    do:
      for(
        l <- Charges.lines(days, plans, currency),
        do: {l.kind, l.class || l.plan, l.quantity, Decimal.to_string(l.amount)}
      )

  test "a whole month within what is included: the plan's price" do
    assert lines(days(1..30, %{seconds: %{"local" => 600}})) == [{"plan", "A", 1, "30.00"}]
    assert lines([]) == []
    assert lines(days(1..30), %{}) == []
  end

  test "a start and suspended days are charged by the day; talk before a suspension still is" do
    assert lines(days(21..30)) == [{"plan", "A", 1, "10.00"}]

    suspended = days(11..30, %{suspended: true, extensions: 50})
    assert lines(days(1..10) ++ suspended) == [{"plan", "A", 1, "10.00"}]
    assert lines(suspended) == []

    [first | rest] = suspended
    first = %{first | seconds: %{"international" => 61, "local" => 60}}
    assert lines([first | rest]) == [{"minutes", "international", 2, "1.00"}]
  end

  test "extensions over the included: the highest day" do
    assert lines(days(1..29) ++ days(30..30, %{extensions: 7})) ==
             [{"plan", "A", 1, "30.00"}, {"extensions", "A", 2, "6.00"}]
  end

  test "minutes: added up per class before rounding, the included ones to the dearest first" do
    # 30 x 61 s = 30.5 min mobile, 300 min local, a class never included, one without a price.
    seconds = %{
      "mobile" => 61,
      "local" => 600,
      "international" => 1,
      "premium" => 999,
      "emergency" => 99
    }

    assert [_plan, {"minutes", "international", 1, "0.50"}, {"minutes", "local", 31, "0.31"}] =
             lines(days(1..30, %{seconds: seconds}))

    # Ten of thirty days: a third of the included minutes.
    assert [_plan, {"minutes", "mobile", 20, "2.00"}] =
             lines(days(1..10, %{seconds: %{"mobile" => 720}}))
  end

  test "another plan in the middle: each for its own days" do
    b = %{@price | monthly: Decimal.new("60"), included_extensions: 10, included_minutes: 0}
    changed = days(1..15, %{extensions: 6}) ++ days(16..30, %{plan_id: :b, extensions: 10})

    assert lines(changed, %{a: {"A", @price}, b: {"B", b}}) ==
             [
               {"plan", "A", 1, "15.00"},
               {"extensions", "A", 1, "1.50"},
               {"plan", "B", 1, "30.00"}
             ]

    assert lines(changed, %{b: {"B", b}}) == [{"plan", "B", 1, "30.00"}]
  end

  test "the currency's smallest unit" do
    price = %{@price | monthly: Decimal.new("100")}
    amount = fn currency -> lines(days(1..10), %{a: {"A", price}}, currency) end
    assert amount.("EUR") == [{"plan", "A", 1, "33.33"}]
    assert amount.("JOD") == [{"plan", "A", 1, "33.333"}]
    assert amount.("JPY") == [{"plan", "A", 1, "33"}]
  end
end
