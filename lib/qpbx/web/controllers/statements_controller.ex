defmodule QPBX.Web.StatementsController do
  @moduledoc """
  Approved billing statements as CSV for an accounting system: the platform's of a month, a
  reseller's own of all months or one. A row per charge, then one for the discount (negative), so a
  statement's rows add up to its total. On a directory, and in a cell that is or was in one, a last column says which
  are of a further statement.
  """
  use QPBX.Web, :controller
  alias QPBX.{Billing, Directory}
  alias QPBX.Web.{CSV, ResellerController}

  @columns ~w(number month approved_at customer customer_id currency organization organization_id
              charge plan destination_class days month_days used quantity price amount)

  def export(conn, params) do
    month = params["month"] && ResellerController.month(params["month"])

    further? = Directory.enabled?() or Billing.over_cells?()

    rows =
      conn.assigns.current_scope
      |> Billing.list_statements(month: month, status: "approved")
      |> Enum.sort_by(& &1.number)
      |> Enum.flat_map(&rows(&1, further?))

    name =
      if month, do: "statements-#{ResellerController.name(month)}.csv", else: "statements.csv"

    columns = if further?, do: @columns ++ ["further"], else: @columns
    CSV.send_rows(conn, name, [columns | rows])
  end

  defp rows(s, further?) do
    head = [
      s.number,
      ResellerController.name(s.month),
      s.approved_at,
      s.customer_name,
      s.reseller_id || s.tenant_id,
      s.currency
    ]

    lines =
      for c <- s.sections, l <- c.lines do
        head ++
          [c.name, c.tenant_id, l.kind, l.plan, l.class] ++
          [l.days, l.month_days, l.used, l.quantity, l.price, l.amount]
      end

    discount = [nil, nil, "discount"] ++ List.duplicate(nil, 7) ++ [Decimal.negate(s.discount)]
    all = if Decimal.positive?(s.discount), do: lines ++ [head ++ discount], else: lines
    if further?, do: Enum.map(all, &(&1 ++ [s.further])), else: all
  end
end
