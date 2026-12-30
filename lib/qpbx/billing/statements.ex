defmodule QPBX.Billing.Statements do
  @moduledoc """
  The monthly statements (`QPBX.Billing.Statement`) made from the companies' days. A company that
  changed its reseller during the month is on both customers' statements, each for its own days. In a directory, or a
  cell that is or was in one, companies whose days come after a customer's statement was approved are on a further one.
  """
  import Ecto.Query
  alias QPBX.Billing.{Charges, Day, Discount, Handover, Price, Source, Statement}
  alias QPBX.Billing.Statement.Section
  alias QPBX.{Core, Repo}
  alias QPBX.Core.Scope

  # Companies whose days are read at once.
  @batch 200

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
  `{:error, :approved}`, or `:changed` when it was worked out again or removed since; `:directory` when its directory bills
  a company on it.
  """
  def approve(%Statement{} = seen, actor) do
    Repo.transaction(fn ->
      lock()

      with %{status: "draft"} = s <- Repo.get(Statement, seen.id) || {:error, :changed},
           true <- s == seen || {:error, :changed},
           true <- billed_here?(s) || {:error, :directory},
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

  defp billed_here?(s) do
    Handover.whose(s.month) != :directory or
      Enum.map(s.sections, & &1.tenant_id) -- Repo.all(Handover.own(s.month)) == []
  end

  @doc "Drafting, approving and dropping days, one at a time: until the caller's transaction ends."
  @spec lock() :: term()
  def lock, do: Repo.query!("SELECT pg_advisory_xact_lock(hashtext('billing_statements'))")

  @doc "Whether the month of `day` is over everywhere and its last calls are counted: from the 2nd of the next."
  def over?(%Date{} = day, now \\ DateTime.utc_now()),
    do: Date.diff(DateTime.to_date(now), Date.end_of_month(day)) >= 2

  @doc """
  Works out the month of `day` from today's prices and discounts: new drafts, the old ones again, a
  draft with nothing left to charge removed; approved ones stay as they are (`further`: beside such a one). `{:ok, statements}`,
  `{:error, :no_currency}` or `{:error, :month_not_over}` (`over?/2`). In a cell a month its directory bills is worked out
  for the companies the cell bills itself (`Handover.own/1`), `{:error, :directory}` without any. Only with `anyway`,
  who wants it all the same: one that a directory the cell has left billed (`:was_in_directory`), and on a
  directory one that cells did not give all of (`{:cells_missing, names}`), then without the days of those that did not,
  audited with their names.
  """
  def draft(%Date{} = day, anyway \\ nil, now \\ DateTime.utc_now()) do
    month = Date.beginning_of_month(day)

    with true <- over?(day, now) || {:error, :month_not_over},
         {:ok, days} <- days(month, Handover.whose(month), anyway),
         {:ok, missing} <- missing(month, anyway) do
      draft_month(month, days, fn -> audit_missing(anyway, month, missing) end)
    end
  end

  defp days(month, :directory, _anyway) do
    if Repo.exists?(Handover.own(month)), do: {:ok, own_days(month)}, else: {:error, :directory}
  end

  defp days(_month, :left, nil), do: {:error, :was_in_directory}
  defp days(month, _whose, _anyway), do: {:ok, Source.days(month)}

  defp own_days(month),
    do: from(d in Source.days(month), where: d.tenant_id in subquery(Handover.own(month)))

  defp missing(month, anyway) do
    held = for s <- Source.of_month(month), Source.held?(s), do: s.cell
    if held == [] or anyway, do: {:ok, held}, else: {:error, {:cells_missing, held}}
  end

  defp audit_missing(_actor, _month, []), do: :ok

  defp audit_missing(actor, month, cells) do
    changes = %{month: Date.to_iso8601(month), cells: cells}
    {:ok, _} = Core.audit(actor, "billing.drafted_incomplete", nil, changes)
  end

  defp draft_month(month, days, audit \\ fn -> :ok end) do
    Repo.transaction(fn ->
      lock()

      saved =
        from(s in Statement, where: s.month == ^month, lock: "FOR UPDATE")
        |> Repo.all()
        |> Enum.group_by(&{&1.reseller_id, &1.tenant_id})

      drafts = for {key, all} <- saved, %{status: "draft"} = s <- all, into: %{}, do: {key, s}
      currency = Core.platform_settings().billing_currency || Repo.rollback(:no_currency)
      # Before the days are read: those that come meanwhile are for the next time.
      Source.drafted(month)
      made = days |> customers(currency) |> beside(saved)

      for {key, s} <- drafts, not is_map_key(made, key), do: Repo.delete!(s)
      audit.()

      for {key, attrs} <- made do
        (drafts[key] || %Statement{month: month})
        |> Ecto.Changeset.change(attrs)
        |> Repo.insert_or_update!()
      end
    end)
  end

  @doc """
  Makes last month's drafts once: from the 2nd, when the month is over everywhere and its last calls
  are counted, to the 8th, should the server have been off; in a cell whose month a directory bills, those of the
  companies the cell bills itself. On a directory each month its cells gave all of, once
  the last one did, and again when something of it changed since.
  """
  def draft_last_month(now \\ DateTime.utc_now()) do
    today = DateTime.to_date(now)
    last = today |> Date.beginning_of_month() |> Date.add(-1) |> Date.beginning_of_month()

    once =
      if today.day in 2..8 and Source.of_month(last) == [] and
           not Repo.exists?(from s in Statement, where: s.month == ^last) do
        days = if Handover.whose(last), do: own_days(last), else: Source.days(last)
        [{last, days}]
      else
        []
      end

    months =
      if Repo.exists?(Price),
        do: once ++ for(m <- Source.due(), over?(m, now), do: {m, Source.days(m)}),
        else: []

    Enum.reduce_while(months, {:ok, []}, fn {month, days}, {:ok, made} ->
      case draft_month(month, days) do
        {:ok, more} -> {:cont, {:ok, made ++ more}}
        error -> {:halt, error}
      end
    end)
  end

  @doc "Whether this installation bills or billed with others: a directory with cells, or a cell that is or was in one."
  @spec over_cells?() :: boolean()
  def over_cells?, do: Repo.exists?(Source) or Repo.exists?(Handover)

  # The customers' months beside what was saved of them.
  defp beside(customers, saved) do
    further? = over_cells?()

    for c <- customers,
        key = {c.reseller_id, c.tenant_id},
        approved = Enum.filter(saved[key] || [], &(&1.status == "approved")),
        attrs = rest(c, approved, further?),
        into: %{},
        do: {key, attrs}
  end

  # What of it came after the customer's approved statements of the month, with their discount.
  defp rest(customer, [], _further?), do: Map.put(customer, :further, false)
  defp rest(_customer, _approved, false), do: nil

  defp rest(customer, [%{discount_percent: percent} | _] = approved, true) do
    known = for s <- approved, id <- known(s), into: MapSet.new(), do: id
    sections = Enum.reject(customer.sections, &(&1.tenant_id in known))

    if sections != [] and Enum.all?(approved, & &1.free) do
      free = Enum.reject(customer.free, &(&1 in known))

      customer
      |> Map.merge(%{sections: sections, free: free, further: true})
      |> Map.merge(totals(sections, percent, customer.currency))
    end
  end

  defp known(s), do: Enum.map(s.sections, & &1.tenant_id) ++ (s.free || [])

  defp customers(days, currency) do
    discounts =
      Map.new(Repo.all(Discount), &{&1.reseller_id || &1.tenant_id, &1.percent})

    in_cells = Source.percents()

    for {{reseller_id, tenant_id}, all} <- by_customer(days, currency),
        {free, companies} = Enum.split_with(all, fn {_, section} -> section == nil end),
        companies != [] do
      # The latest name.
      {last, _} = Enum.max_by(companies, fn {day, _} -> day.day end, Date)
      sections = companies |> Enum.map(&elem(&1, 1)) |> Enum.sort_by(&{&1.name, &1.tenant_id})

      # A direct company's in a cell is set there.
      percent =
        if tenant_id && last.cell_id,
          do: in_cells[{last.cell_id, tenant_id}],
          else: discounts[reseller_id || tenant_id]

      %{
        reseller_id: reseller_id,
        tenant_id: tenant_id,
        customer_name: if(reseller_id, do: last.reseller_name, else: last.tenant_name),
        currency: currency,
        sections: sections,
        free: for({day, nil} <- free, do: day.tenant_id)
      }
      |> Map.merge(totals(sections, percent, currency))
    end
  end

  # A month may have hundreds of thousands of days: some companies' at a time, of which only the charges are kept.
  defp by_customer(days, currency) do
    prices = Map.new(Repo.all(Price), &{&1.plan_id, &1})

    plans =
      for p <- Core.list_plans(), price = prices[p.id], into: %{}, do: {p.id, {p.name, price}}

    from(d in exclude(days, :order_by), distinct: true, select: d.tenant_id)
    |> Repo.all()
    |> Enum.chunk_every(@batch)
    |> Enum.flat_map(fn ids ->
      from(d in days, where: d.tenant_id in ^ids)
      |> Repo.all()
      |> Enum.group_by(&{customer(&1), &1.tenant_id})
      |> Enum.map(&section(&1, plans, currency))
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp customer(%Day{reseller_id: nil, tenant_id: id}), do: {nil, id}
  defp customer(%Day{reseller_id: id}), do: {id, nil}

  defp section({{customer, id}, days}, plans, currency) do
    last = List.last(days)

    case Charges.lines(days, plans, currency) do
      [] ->
        {customer, {last, nil}}

      lines ->
        total = sum(Enum.map(lines, & &1.amount))

        {customer,
         {last, %Section{tenant_id: id, name: last.tenant_name, lines: lines, total: total}}}
    end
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
