defmodule QPBX.Web.Api.BillingController do
  @moduledoc """
  Billing (platform keys, `docs/BILLING.md`): the plans' prices, the customers' discounts and the
  monthly statements (a reseller's key reads its own approved ones). The currency is `billing_currency` in the platform settings. Amounts are decimal strings.
  """
  use QPBX.Web, :api_controller
  alias QPBX.{Billing, Core}
  alias QPBX.Billing.{Discount, Price, Statement}

  @tag "Billing"
  @price Schemas.of(Price, "PlanPrices")
  @discount Schemas.of(Discount, "Discount")
  @statement Schemas.of(Statement, "Statement")
  @month %{type: "string", format: "date", description: "any day of the month"}

  def operation(:index),
    do:
      op(@tag, "List the plans' prices (a plan without any is not billed)", "read", :platform,
        response: {:list, @price}
      )

  def operation(:update),
    do:
      op(
        @tag,
        "Set a plan's prices; what is not sent stays. minute_prices: a price per destination class",
        "admin",
        :platform,
        body:
          Schemas.input(Price, "PlanPricesInput") |> pop_in([:properties, :plan_id]) |> elem(1),
        response: @price
      )

  def operation(:delete),
    do:
      op(@tag, "Remove a plan's prices: it is not billed any more", "admin", :platform,
        response: nil
      )

  def operation(:discounts),
    do: op(@tag, "List the discounts", "read", :platform, response: {:list, @discount})

  def operation(:tenant_discount),
    do:
      discount_op(
        "Set the percentage off a tenant's statements (null: none; 422 has_reseller for a reseller's)"
      )

  def operation(:reseller_discount),
    do: discount_op("Set the percentage off a reseller's statements (null: none)")

  def operation(:statements),
    do:
      op(@tag, "List the statements, newest first", "read", :platform,
        reseller: true,
        params:
          Page.params() ++
            [
              query("month", "one month's: any day of it", %{type: "string", format: "date"}),
              query("status", "a reseller's key sees approved ones only", %{
                type: "string",
                enum: ~w(draft approved)
              })
            ],
        response: {:list, @statement}
      )

  def operation(:statement),
    do: op(@tag, "Get a statement", "read", :platform, reseller: true, response: @statement)

  def operation(:draft),
    do:
      op(
        @tag,
        "Work out a month's drafts again from today's prices and discounts; approved statements stay (422 month_not_over before the 2nd of the next month, no_currency)",
        "admin",
        :platform,
        body: %{
          "x-name": "StatementDraftInput",
          type: "object",
          required: ["month"],
          properties: %{month: @month}
        },
        response: nil
      )

  def operation(:approve),
    do:
      op(
        @tag,
        "Approve a draft: it gets its number and never changes (422 approved when it already is)",
        "admin",
        :platform,
        response: @statement
      )

  defp discount_op(summary),
    do:
      op(@tag, summary, "admin", :platform,
        body: %{
          "x-name": "DiscountInput",
          type: "object",
          required: ["percent"],
          properties: %{percent: %{type: ["string", "number", "null"]}}
        },
        response: nil
      )

  def index(conn, _), do: whole_list(conn, Billing.list_prices())

  def update(conn, %{"plan_id" => id} = p),
    do: reply(conn, Billing.put_prices(Core.get_plan!(id), p, actor(conn)))

  def delete(conn, %{"plan_id" => id}) do
    with {:ok, _} = ok <- Billing.delete_prices(Core.get_plan!(id), actor(conn)),
         do: reply(conn, ok, 204)
  end

  def discounts(conn, _), do: whole_list(conn, Billing.list_discounts())

  def tenant_discount(conn, %{"id" => id} = p), do: discount(conn, Core.get_tenant!(id), p)
  def reseller_discount(conn, %{"id" => id} = p), do: discount(conn, Core.get_reseller!(id), p)

  def statements(conn, p) do
    with {:ok, month} <- month(p["month"]) do
      keyset_paged(conn, p, :inserted_at, fn limit, before ->
        Billing.list_statements(scope(conn),
          month: month,
          status: p["status"],
          limit: limit,
          before: before
        )
      end)
    end
  end

  def statement(conn, %{"id" => id}), do: reply(conn, Billing.get_statement(scope(conn), id))

  def draft(conn, p) do
    case month(p["month"]) do
      {:ok, %Date{} = month} -> reply(conn, Billing.draft_statements(month), 204)
      {:ok, nil} -> {:error, {:bad_request, "month is required"}}
      error -> error
    end
  end

  def approve(conn, %{"id" => id}) do
    case Billing.get_statement(scope(conn), id) do
      nil -> reply(conn, nil)
      s -> reply(conn, Billing.approve_statement(s, actor(conn)))
    end
  end

  defp month(nil), do: {:ok, nil}

  defp month(text) do
    with {:error, _} <- Date.from_iso8601(to_string(text)),
         do: {:error, {:bad_request, "month must be a date, such as 2027-04-01"}}
  end

  defp discount(conn, owner, %{"percent" => percent}),
    do: reply(conn, Billing.put_discount(owner, percent, actor(conn)), 204)

  defp discount(_conn, _owner, _), do: {:error, {:bad_request, "percent is required"}}
end
