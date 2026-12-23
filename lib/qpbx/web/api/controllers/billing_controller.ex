defmodule QPBX.Web.Api.BillingController do
  @moduledoc """
  Billing (platform keys, `docs/BILLING.md`): the plans' prices and the customers' discounts. The
  currency is `billing_currency` in the platform settings. Amounts are decimal strings.
  """
  use QPBX.Web, :api_controller
  alias QPBX.{Billing, Core}
  alias QPBX.Billing.{Discount, Price}

  @tag "Billing"
  @price Schemas.of(Price, "PlanPrices")
  @discount Schemas.of(Discount, "Discount")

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

  defp discount(conn, owner, %{"percent" => percent}),
    do: reply(conn, Billing.put_discount(owner, percent, actor(conn)), 204)

  defp discount(_conn, _owner, _), do: {:error, {:bad_request, "percent is required"}}
end
