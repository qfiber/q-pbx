defmodule QPBX.Billing do
  @moduledoc """
  Public API of billing: what each reseller and each company without one owes a month, for an
  accounting system to invoice. See `lib/qpbx/billing/README.md`.
  """
  use Boundary,
    deps: [QPBX.Core, QPBX.Repo, QPBX.Telephony],
    exports: [Price, Discount, Source, Statement, Statement.Section, Statement.Line]

  import Ecto.Query, only: [from: 2]

  alias QPBX.Billing.{
    Claims,
    Discount,
    Handover,
    LeftOver,
    Price,
    SharedPrices,
    Source,
    Statements
  }

  alias QPBX.Core
  alias QPBX.Core.{Plan, Reseller, SharedSettings, Tenant}
  alias QPBX.Repo

  ## Prices

  @doc "Every priced plan's prices."
  def list_prices, do: Repo.all(from p in Price, order_by: p.plan_id)

  @doc "A plan's prices, new ones when it has none (it is not billed then)."
  def prices(%Plan{id: id}), do: Repo.get(Price, id) || %Price{plan_id: id}

  def change_prices(%Price{} = price, attrs \\ %{}) do
    classes = Enum.map(Core.list_destination_classes(), & &1.key)
    cs = Price.changeset(price, attrs, classes)

    if Core.platform_settings().billing_currency,
      do: cs,
      else: Ecto.Changeset.add_error(cs, :monthly, "choose the currency first")
  end

  @doc "Saves a plan's prices, audited: from then on it is billed."
  def put_prices(%Plan{} = plan, attrs, actor) do
    with :ok <- SharedSettings.changeable() do
      cs = plan |> prices() |> change_prices(attrs)

      commit(
        fn -> Repo.insert_or_update(cs) end,
        actor,
        "billing.prices",
        plan,
        texts(cs.changes)
      )
    end
  end

  @doc "Takes a plan's prices away, audited: it is not billed any more. nil when it has none."
  def delete_prices(%Plan{} = plan, actor) do
    with :ok <- SharedSettings.changeable(),
         %Price{} = price <- Repo.get(Price, plan.id),
         do: commit(fn -> Repo.delete(price) end, actor, "billing.prices_removed", plan, %{})
  end

  ## The prices a directory copies to its cells (QPBX.Billing.SharedPrices)

  defdelegate shared_settings(), to: SharedPrices, as: :export
  defdelegate apply_shared_settings(content, own, was), to: SharedPrices, as: :put
  defdelegate billed_plans(), to: SharedPrices
  defdelegate billed_resellers(), to: SharedPrices

  ## Discounts

  @doc "Every discount."
  def list_discounts, do: Repo.all(from d in Discount, order_by: d.inserted_at)

  @doc """
  Sets the percentage off a reseller's or a company's statements (nil or "": none), audited.
  `{:error, :has_reseller}` for a reseller's company: its reseller is the customer. In a cell a reseller's is off what the
  cell bills itself.
  """
  def put_discount(%Tenant{reseller_id: rid}, _percent, _actor) when is_binary(rid),
    do: {:error, :has_reseller}

  def put_discount(%mod{id: id} = owner, percent, actor) when mod in [Tenant, Reseller] do
    key = if mod == Tenant, do: :tenant_id, else: :reseller_id
    current = Repo.get_by(Discount, [{key, id}])

    cond do
      percent not in [nil, ""] ->
        cs =
          (current || struct(Discount, [{key, id}])) |> Discount.changeset(%{percent: percent})

        commit(
          fn -> Repo.insert_or_update(cs) end,
          actor,
          "billing.discount",
          owner,
          texts(cs.changes)
        )

      current ->
        commit(fn -> Repo.delete(current) end, actor, "billing.discount", owner, %{percent: nil})

      true ->
        {:ok, nil}
    end
  end

  ## Statements (QPBX.Billing.Statements)

  defdelegate list_statements(scope, opts \\ []), to: Statements, as: :list
  defdelegate get_statement(scope, id), to: Statements, as: :get
  defdelegate draft_statements(month, anyway \\ nil), to: Statements, as: :draft
  defdelegate approve_statement(statement, actor), to: Statements, as: :approve
  defdelegate over_cells?(), to: Statements

  @doc "Counts the companies' days now, not only at the next hour: a company comes, or the last of one goes (`QPBX.Moves`)."
  @spec record_days() :: :ok
  defdelegate record_days(), to: QPBX.Billing.Day, as: :record

  ## Over several cells (`docs/BILLING.md`). On the directory, for `QPBX.Directory.BillingDays`: the cells' days

  defdelegate open_cell_months(cell, since, today), to: Source, as: :open
  defdelegate cell_billed_since(cell, since, today), to: Source, as: :since
  defdelegate wanted_days(cell_id, today, done), to: Source, as: :wanted
  defdelegate take_days(cell_id, month, range, answer), to: Source, as: :take
  defdelegate approved_in_cell(cell_id, approved), to: Source, as: :approved
  defdelegate cell_discounts(cell_id, discounts, moved \\ %{}), to: Source, as: :discounts
  defdelegate cell_gave_none(cell_id, text), to: Source, as: :failed
  defdelegate cell_gone(cell_id), to: Source, as: :gone
  defdelegate cells_of_days(tenant_ids), to: Source, as: :cells_of
  defdelegate billable_plans(), to: Source, as: :plans
  defdelegate days_left_over(joined), to: LeftOver, as: :list
  defdelegate drop_days(cell, actor), to: LeftOver, as: :drop
  defdelegate claimed_months(), to: Claims, as: :list
  defdelegate accept_months(cell_id, from, actor), to: Claims, as: :accept
  defdelegate refuse_months(cell_id, from, actor), to: Claims, as: :refuse
  defdelegate cell_own_before(cell_id), to: Claims, as: :own_before

  @doc "The cells of a month (its first day) with what they gave of it, by name (`QPBX.Billing.Source`)."
  defdelegate month_cells(month), to: Source, as: :of_month
  @doc "Whether the month's statements wait for this one."
  defdelegate cell_missing?(source), to: Source, as: :held?

  ## In a cell (QPBX.Billing.Handover)

  defdelegate joined_directory(authority), to: Handover, as: :joined
  defdelegate left_directory(), to: Handover, as: :left
  defdelegate billed_here_before(month), to: Handover, as: :own_before
  defdelegate days_for_directory(from, to), to: Handover, as: :answer

  @doc "Who bills a month (its first day): `:directory`, `:left` (a directory this cell has left) or nil: this installation."
  defdelegate whose_month(month), to: Handover, as: :whose

  @doc "Whether companies are billed here in a month (its first day) that a directory bills: on plans or under resellers of this cell's own."
  def billed_here?(month), do: Repo.exists?(Handover.own(month))

  @doc "The first month this cell's directory bills, or nil."
  defdelegate directory_since(), to: Handover, as: :since

  defp commit(write, actor, action, target, changes) do
    Repo.transaction(fn ->
      with {:ok, saved} <- write.(),
           {:ok, _} <- Core.audit(actor, action, target, changes) do
        saved
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp texts(changes) do
    Map.new(changes, fn
      {k, %Decimal{} = d} -> {k, Decimal.to_string(d, :normal)}
      other -> other
    end)
  end
end
