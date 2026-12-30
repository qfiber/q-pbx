defmodule QPBX.Web.Api.BillingController do
  @moduledoc """
  Billing (platform keys, `docs/BILLING.md`): the plans' prices, the customers' discounts and the
  monthly statements (a reseller's key reads its own approved ones). The currency is `billing_currency` in the platform settings. Amounts are decimal strings.
  """
  use QPBX.Web, :api_controller
  alias QPBX.{Billing, Core, Directory}
  alias QPBX.Billing.{Discount, Price, Statement}

  @tag "Billing"
  @price Schemas.of(Price, "PlanPrices")
  @discount Schemas.of(Discount, "Discount")
  @statement Schemas.of(Statement, "Statement")
  @month %{type: "string", format: "date", description: "any day of the month"}
  @months %{type: "array", items: %{type: "string", format: "date"}}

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
        "Work out a month's drafts again from today's prices and discounts; approved statements stay (422 month_not_over before the 2nd of the next month, no_currency; only with anyway: cells_missing on a directory whose cells did not give all of the month, was_in_directory in a cell that has left the directory which billed it; 409 set_by_directory in a cell whose directory bills the month, unless companies on plans or under resellers of the cell's own are billed there)",
        "admin",
        :platform,
        body: %{
          "x-name": "StatementDraftInput",
          type: "object",
          required: ["month"],
          properties: %{
            month: @month,
            anyway: %{
              type: "boolean",
              default: false,
              description:
                "without the days of the cells that did not give all of the month (audited with their names)"
            }
          }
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

  def operation(:removed_cells),
    do:
      op(
        @tag,
        "On a directory: the removed cells with days that are on no approved statement. months can be dropped, with days of so many companies; those in stay cannot, since companies of the cell are on approved statements of them or the cell gave them under another name too",
        "read",
        :platform,
        response:
          objects(%{
            id: %{type: "string", format: "uuid"},
            name: %{type: "string"},
            companies: %{type: "integer"},
            months: @months,
            stay: @months
          })
      )

  def operation(:drop_days),
    do:
      op(
        @tag,
        "Drop those days of a removed cell: it bills these months itself, and drafts are made without them",
        "admin",
        :platform,
        response: %{
          type: "object",
          properties: %{days: %{type: "integer"}, months: @months, stay: @months}
        }
      )

  def operation(:claimed_months),
    do:
      op(
        @tag,
        "On a directory: the cells that say it bills months from before it knew them; nobody does until these are accepted or refused",
        "read",
        :platform,
        response:
          objects(%{
            id: %{type: "string", format: "uuid"},
            name: %{type: "string"},
            months: @months
          })
      )

  def operation(:accept_months),
    do: decide_op("Accept a cell's months: its days of them are asked for and billed here")

  def operation(:refuse_months),
    do: decide_op("Refuse a cell's months: the cell is told that they are its own to bill")

  defp decide_op(summary),
    do:
      op(@tag, summary <> " (422 changed when from is not the first of them)", "admin", :platform,
        body: %{
          "x-name": "ClaimedMonthsInput",
          type: "object",
          required: ["from"],
          properties: %{from: %{type: "string", format: "date"}}
        },
        response: nil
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

  def removed_cells(conn, _), do: whole_list(conn, Directory.cells_left_over())

  def drop_days(conn, %{"id" => id}), do: reply(conn, Directory.drop_days(id, actor(conn)))

  def claimed_months(conn, _), do: whole_list(conn, Billing.claimed_months())

  def accept_months(conn, %{"id" => id} = p),
    do: reply(conn, Billing.accept_months(id, p["from"], actor(conn)), 204)

  def refuse_months(conn, %{"id" => id} = p),
    do: reply(conn, Billing.refuse_months(id, p["from"], actor(conn)), 204)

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
      {:ok, %Date{} = month} ->
        anyway = if p["anyway"] == true, do: actor(conn)
        reply(conn, Billing.draft_statements(month, anyway), 204)

      {:ok, nil} ->
        {:error, {:bad_request, "month is required"}}

      error ->
        error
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
