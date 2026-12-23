defmodule QPBX.Billing.Statements do
  @moduledoc """
  The monthly statements (`QPBX.Billing.Statement`) made from the companies' days. A company that
  changed its reseller during the month is on both customers' statements, each for its own days.
  """
  import Ecto.Query
  alias QPBX.Billing.{Charges, Day, Discount, Price, Statement}
  alias QPBX.Billing.Statement.Section
  alias QPBX.{Core, Repo}
  alias QPBX.Core.Scope

  @doc """
  Statements the scope may see (the platform all, a reseller its own approved ones), newest first.
  Options: `month` (any day of it), `status`, `limit`, `before` (`{inserted_at, id}`).
  """
  def list(%Scope{} = scope, opts \\ []) do
    q =
      Enum.reduce(opts, visible(scope), fn
        {_, nil}, q -> q
        {:month, day}, q -> where(q, month: ^Date.beginning_of_month(day))
        {:status, status}, q -> where(q, status: ^status)
        {:limit, n}, q -> limit(q, ^n)
        {:before, {at, id}}, q -> older(q, at, id)
      end)

    Scope.run(scope, fn -> Repo.all(order_by(q, desc: :inserted_at, desc: :id)) end)
  end

  defp older(q, at, id),
    do:
      where(q, [s], fragment("(?, ?) < (?, ?)", s.inserted_at, s.id, ^at, type(^id, :binary_id)))

  @doc "One statement the scope may see, or nil."
  def get(%Scope{} = scope, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Scope.run(scope, fn -> Repo.one(where(visible(scope), id: ^id)) end)
      :error -> nil
    end
  end

  defp visible(%Scope{kind: :platform}), do: Statement

  defp visible(%Scope{kind: :reseller, reseller_id: id}),
    do: where(Statement, reseller_id: ^id, status: "approved")

  @doc """
  Approves the draft as the caller saw it: from then on it has the next number and never changes.
  `{:error, :approved}`, or `:changed` when it was worked out again or removed since.
  """
  def approve(%Statement{} = seen, actor) do
    Repo.transaction(fn ->
      lock()

      with %{status: "draft"} = s <- Repo.get(Statement, seen.id) || {:error, :changed},
           true <- s == seen || {:error, :changed},
           number = (Repo.aggregate(Statement, :max, :number) || 0) + 1,
           {:ok, s} <-
             s
             |> Ecto.Changeset.change(
               status: "approved",
               number: number,
               approved_at: DateTime.utc_now(:second)
             )
             |> Repo.update(),
           # No tenant: not in the customer's own log, and it may be deleted by now.
           {:ok, _} <-
             Core.audit(actor, "billing.approved", %{s | tenant_id: nil}, %{
               number: number,
               customer: s.customer_name,
               month: Date.to_iso8601(s.month)
             }) do
        s
      else
        %Statement{} -> Repo.rollback(:approved)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # Drafting and approving, one at a time.
  defp lock, do: Repo.query!("SELECT pg_advisory_xact_lock(hashtext('billing_statements'))")

  @doc "Whether the month of `day` is over everywhere and its last calls are counted: from the 2nd of the next."
  def over?(%Date{} = day, now \\ DateTime.utc_now()),
    do: Date.diff(DateTime.to_date(now), Date.end_of_month(day)) >= 2

  @doc """
  Works out the month of `day` from today's prices and discounts: new drafts, the old ones again, a
  draft with nothing left to charge removed; approved ones stay as they are. `{:ok, statements}`,
  `{:error, :no_currency}` or `{:error, :month_not_over}` (`over?/2`).
  """
  def draft(%Date{} = day, now \\ DateTime.utc_now()) do
    if over?(day, now),
      do: draft_month(Date.beginning_of_month(day)),
      else: {:error, :month_not_over}
  end

  defp draft_month(month) do
    Repo.transaction(fn ->
      lock()

      saved =
        from(s in Statement, where: s.month == ^month, lock: "FOR UPDATE")
        |> Repo.all()
        |> Map.new(&{{&1.reseller_id, &1.tenant_id}, &1})

      currency = Core.platform_settings().billing_currency || Repo.rollback(:no_currency)
      made = for c <- customers(month, currency), into: %{}, do: {{c.reseller_id, c.tenant_id}, c}

      for {key, %{status: "draft"} = s} <- saved, not is_map_key(made, key), do: Repo.delete!(s)

      for {key, attrs} <- made, saved[key] == nil or saved[key].status == "draft" do
        (saved[key] || %Statement{month: month})
        |> Ecto.Changeset.change(attrs)
        |> Repo.insert_or_update!()
      end
    end)
  end

  @doc """
  Makes last month's drafts once: from the 2nd, when the month is over everywhere and its last calls
  are counted, to the 8th, should the server have been off.
  """
  def draft_last_month(now \\ DateTime.utc_now()) do
    today = DateTime.to_date(now)
    last = today |> Date.beginning_of_month() |> Date.add(-1) |> Date.beginning_of_month()

    if today.day in 2..8 and Repo.exists?(Price) and
         not Repo.exists?(from s in Statement, where: s.month == ^last),
       do: draft(last, now),
       else: {:ok, []}
  end

  defp customers(month, currency) do
    prices = Map.new(Repo.all(Price), &{&1.plan_id, &1})

    plans =
      for p <- Core.list_plans(), price = prices[p.id], into: %{}, do: {p.id, {p.name, price}}

    discounts =
      Map.new(Repo.all(Discount), &{&1.reseller_id || &1.tenant_id, &1.percent})

    days =
      Repo.all(
        from d in Day,
          where: d.day >= ^month and d.day <= ^Date.end_of_month(month),
          order_by: d.day
      )

    for {{reseller_id, tenant_id}, days} <- Enum.group_by(days, &customer/1),
        sections = sections(days, plans, currency),
        sections != [] do
      last = List.last(days)

      %{
        reseller_id: reseller_id,
        tenant_id: tenant_id,
        customer_name: if(reseller_id, do: last.reseller_name, else: last.tenant_name),
        currency: currency,
        sections: sections
      }
      |> Map.merge(totals(sections, discounts[reseller_id || tenant_id], currency))
    end
  end

  defp customer(%Day{reseller_id: nil, tenant_id: id}), do: {nil, id}
  defp customer(%Day{reseller_id: id}), do: {id, nil}

  defp sections(days, plans, currency) do
    for {id, days} <- Enum.group_by(days, & &1.tenant_id),
        lines = Charges.lines(days, plans, currency),
        lines != [] do
      %Section{
        tenant_id: id,
        name: List.last(days).tenant_name,
        lines: lines,
        total: sum(Enum.map(lines, & &1.amount))
      }
    end
    |> Enum.sort_by(&{&1.name, &1.tenant_id})
  end

  defp totals(sections, percent, currency) do
    subtotal = sum(Enum.map(sections, & &1.total))

    discount =
      subtotal |> Decimal.mult(percent || 0) |> Decimal.div(100) |> Charges.round_to(currency)

    %{
      subtotal: subtotal,
      discount_percent: percent,
      discount: discount,
      total: Decimal.sub(subtotal, discount)
    }
  end

  defp sum(amounts), do: Enum.reduce(amounts, Decimal.new(0), &Decimal.add/2)
end
