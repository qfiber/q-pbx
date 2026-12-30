defmodule QPBX.Directory.BillingRandomTest do
  @moduledoc """
  Two cells that join, leave, are removed and come back at random, silent now and then, with companies that change their
  plan and reseller, a reseller deleted, discounts, dropped days and approvals at random times: each company's month is
  billed once, somewhere, for what an installation without a directory bills (G-7).
  """
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  import QPBX.MadeUpCells, only: [cell: 2]
  alias QPBX.{Billing, Core, Directory, DirectoryNginx}
  alias QPBX.Billing.{Day, Discount, Handover, Source, Statement, Statements}
  alias QPBX.Directory.{BillingDays, Cell}

  @moduletag :capture_log
  @actor {:system, "t"}
  @cells ~w(c1 c2)
  @days Date.range(~D[2026-01-01], ~D[2026-03-12])
  @months [~D[2026-01-01], ~D[2026-02-01]]
  # What a cell, and the installation without a directory (`single`), has of its own: each in a schema of the database.
  @tables ~w(billing_days billing_statements billing_handover billing_sources billing_cell_discounts billing_discounts
             billing_prices plans)

  setup do
    DirectoryNginx.setup_directory()
    {:ok, _} = Core.update_platform_settings(%{billing_currency: "EUR"}, @actor)
    [own | plans] = for price <- ~w(41.50 29.99 57.10), do: plan(price)
    [kept, deleted] = for _ <- 1..2, do: elem(reseller_admin_fixture(%{plan_ids: plans}), 0)

    for schema <- ["single" | @cells] do
      Repo.query!("CREATE SCHEMA #{schema}")

      for t <- @tables,
          do: Repo.query!("CREATE TABLE #{schema}.#{t} (LIKE public.#{t} INCLUDING ALL)")

      for t <- ~w(plans billing_prices),
          do: Repo.query!("INSERT INTO #{schema}.#{t} SELECT * FROM public.#{t}")
    end

    # A plan of the cells' own.
    Repo.query!("DELETE FROM plans WHERE id = $1", [Ecto.UUID.dump!(own)])
    discount(["public", "single" | @cells], %{reseller_id: kept.id, percent: 10})

    %{own_plan: own, plans: plans, kept: kept, deleted: deleted}
  end

  defp plan(monthly) do
    plan = plan_fixture()

    prices = %{
      monthly: monthly,
      extension_price: "3.33",
      included_extensions: 2,
      included_minutes: 100,
      included_classes: ["local"],
      minute_prices: %{"local" => "0.031", "mobile" => "0.17"}
    }

    {:ok, _} = Billing.put_prices(plan, prices, @actor)
    plan.id
  end

  defp discount(schemas, attrs) do
    for schema <- schemas, do: on(schema, fn -> Repo.insert!(struct(Discount, attrs)) end)
  end

  defp on(schema, run, args \\ []) do
    Repo.query!("SET search_path TO #{schema}, public")
    apply(run, args)
  after
    Repo.query!("SET search_path TO public")
  end

  # Of the first fifty those that need the most of it: a further statement, days dropped (also beside
  # approved ones) and given again, a deletion heard late.
  for {seed, new_names?} <- [
        {9, false},
        {20, false},
        {22, false},
        {28, false},
        {74, false},
        {72, true}
      ] do
    test "seed #{seed}#{if new_names?, do: ", with new names"}", c do
      :rand.seed(:exsss, {unquote(seed), 7, 7})
      {:ok, now} = Agent.start_link(fn -> %{} end)
      answers = Map.new(@cells, &{&1, answer(now, &1)})
      url = DirectoryNginx.start({QPBX.MadeUpCells.Answering, {self(), answers}})

      # `at`: `:in` the directory, `:out`, or `:removed` there without knowing it. `own`: from when on a reseller is the
      # cell's own.
      state = %{at: %{"c1" => :out, "c2" => :out}, companies: [], own: %{}, gone?: false}
      # Its names on the directory, the one of now first.
      state = Map.put(state, :names, Map.new(@cells, &{&1, [&1]}))
      c = Map.put(c, :new_names?, unquote(new_names?))
      c = Map.merge(c, %{now: now, url: url, first: Map.new(@cells, &{&1, an_id()})})
      state = %{state | own: for({n, id} <- c.first, into: %{}, do: {{n, id}, @days.first})}
      state = for n <- @cells, _ <- 1..3, reduce: state, do: (s -> company(s, c, n))
      state = Enum.reduce(@days, state, &day(&2, c, &1))
      finish(state, c, Date.add(@days.last, 1))
    end
  end

  # A cell answers as it is, also in pieces; now and then not at all, or not from the second week on.
  defp answer(now, name) do
    fn "days", %{"from" => from, "to" => to} ->
      %{day: day, at: at, up: up} = Agent.get(now, & &1)
      silent? = up[name] == false or (up[name] == :half and not String.ends_with?(from, "-01"))
      [from, to] = Enum.map([from, to], &Date.from_iso8601!/1)
      most = if rem(day.day, 2) == 0, do: 9, else: 10_000

      if silent? or at[name] != :in,
        do: {500, "no"},
        else: on(name, &Handover.answer/4, [from, to, day, most])
    end
  end

  defp chance?(share), do: :rand.uniform() < share
  # Only where cells take new names.
  defp chance?(share, c), do: c.new_names? and chance?(share)

  # There cells come back and days are dropped more often, and less is approved: a whole month is then still a draft.
  defp often(share, c), do: if(c.new_names?, do: share * 5, else: share)
  # The same for the same seed.
  defp an_id, do: Ecto.UUID.load!(:rand.bytes(16))

  ## Companies

  defp company(s, c, name) do
    id = an_id()
    if chance?(0.5), do: discount([name, "single"], %{tenant_id: id, percent: 25})
    new = %{id: id, cell: name, plan: a_plan(s, c, name), reseller: a_reseller(s, c, name)}
    %{s | companies: [new | s.companies]}
  end

  # In a directory only its plans and resellers are offered, also a deleted one the cell has not heard of.
  defp a_plan(s, c, name),
    do: if(s.at[name] == :out and chance?(0.4), do: c.own_plan, else: Enum.random(c.plans))

  defp a_reseller(s, c, name) do
    known = for r <- [c.kept, c.deleted], not is_map_key(s.own, {name, r.id}), do: r.id

    if s.at[name] == :out and chance?(0.2),
      do: c.first[name],
      else: Enum.random([nil, nil | known])
  end

  defp record(s, c, day) do
    rows =
      for x <- s.companies do
        own_since = s.own[{x.cell, x.reseller}]

        own? =
          s.at[x.cell] == :out or x.plan == c.own_plan or
            (own_since != nil and not Date.before?(day, own_since))

        {x.cell,
         %{
           tenant_id: x.id,
           day: day,
           tenant_name: "T",
           reseller_id: x.reseller,
           reseller_name: x.reseller && "R",
           plan_id: x.plan,
           extensions: :rand.uniform(6),
           suspended: chance?(0.05),
           seconds: %{"local" => :rand.uniform(900), "mobile" => :rand.uniform(200)},
           own: own?
         }}
      end

    for {name, rows} <- Enum.group_by(rows, &elem(&1, 0), &elem(&1, 1)),
        schema <- [name, "single"],
        do: on(schema, fn -> Repo.insert_all(Day, rows) end)
  end

  ## A day

  defp day(s, c, day) do
    s = Enum.reduce(@cells, s, &move(&2, c, day, &1))

    s =
      if not s.gone? and day.day > 9 and chance?(if(c.new_names?, do: 0.01, else: 0.05)),
        do: delete_reseller(s, c, day),
        else: s

    s = Enum.reduce(@cells, s, &if(chance?(0.03), do: company(&2, c, &1), else: &2))
    s = %{s | companies: for(x <- s.companies, not chance?(0.004), do: change(x, s, c))}
    record(s, c, day)
    bill(s, c, day)
    s
  end

  defp change(x, s, c) do
    x = if chance?(0.02), do: %{x | plan: a_plan(s, c, x.cell)}, else: x
    if chance?(0.015), do: %{x | reseller: a_reseller(s, c, x.cell)}, else: x
  end

  defp bill(s, c, day) do
    up = Map.new(@cells, &{&1, Enum.random([true, true, true, :half, false])})
    Agent.update(c.now, fn _ -> %{day: day, at: s.at, up: up} end)
    if chance?(0.7), do: :ok = BillingDays.collect(day)
    if chance?(0.2, c), do: accept_claims()
    if day.day > 1, do: draft(day)
    if day.day > 3 and chance?(if(c.new_names?, do: 0.04, else: 0.2)), do: approve()
    drop(often(0.05, c))
  end

  defp draft(day) do
    for schema <- ["public" | @cells],
        do: on(schema, fn -> {:ok, _} = Statements.draft_last_month(noon(day)) end)
  end

  defp noon(day), do: DateTime.new!(day, ~T[12:30:00])

  defp approve do
    for schema <- ["public" | @cells], do: on(schema, &approve_some/0)
  end

  defp approve_some do
    from(s in Statement, where: s.status == "draft")
    |> Repo.all()
    |> Enum.sort_by(&{&1.month, hd(&1.sections).tenant_id})
    |> Enum.filter(fn _ -> chance?(0.5) end)
    |> Enum.each(&Billing.approve_statement(&1, @actor))
  end

  ## Cells and resellers

  defp move(s, c, day, name),
    do: move(s.at[name], s, c, day, name, Repo.get_by(Cell, name: hd(s.names[name])))

  defp move(:out, s, c, day, name, cell) do
    cond do
      chance?(0.08) -> enter(s, c, day, name, cell)
      cell && is_nil(cell.removed_at) && chance?(0.2) -> remove(s, cell)
      true -> s
    end
  end

  defp move(:in, s, c, day, name, cell) do
    cond do
      chance?(0.02) -> leave(s, c, day, name)
      chance?(often(0.02, c)) -> s |> remove(cell) |> put_in([:at, name], :removed)
      s.gone? and chance?(0.1) -> hear(s, c, name, Date.add(Date.end_of_month(day), 1))
      true -> s
    end
  end

  defp move(:removed, s, c, day, name, cell) do
    cond do
      chance?(0.1) -> leave(s, c, day, name)
      chance?(often(0.1, c)) -> s |> leave(c, day, name) |> enter(c, day, name, cell)
      true -> s
    end
  end

  defp enter(s, c, day, name, cell) do
    address = c.url <> "/cells/" <> name
    known = hd(s.names[name])
    if cell && is_nil(cell.removed_at), do: {:ok, _} = Directory.remove_cell(known, @actor)

    s = invite(s, day, name, cell, address, cell != nil and new_name?(s, c, day, name))

    joined = [joined_at: noon(day)]
    Repo.update_all(from(x in Cell, where: x.name == ^hd(s.names[name])), set: joined)
    on(name, fn -> Handover.joined("authority", day) end)
    joined = Enum.map(Directory.joined_cells(), & &1.name)

    for r <- [c.kept, c.deleted],
        r == c.kept or not s.gone?,
        do: :ok = Directory.put_reseller_cells(r, joined, @actor)

    put_in(s.at[name], :in)
  end

  # Once, with a whole month given before, and not after the deletion: a deleted reseller's days are taken by name.
  defp new_name?(s, c, day, name),
    do: c.new_names? and day.month > 1 and s.names[name] == [name] and not s.gone?

  # Again as it was, else as a new cell.
  defp invite(s, day, name, cell, address, new?) do
    known = hd(s.names[name])

    if cell && not new? && chance?(0.5) do
      {:ok, same, _} =
        Directory.invite_cell(%{name: known, address: "https://#{known}.test"}, @actor, true)

      back = [fingerprint: known, removed_at: nil, token_hash: nil, address: address]
      same |> Ecto.Changeset.change(back) |> Repo.update!()
      s
    else
      if cell, do: {:ok, _} = Directory.release_cell(known, @actor)

      s = if new?, do: put_in(s.names[name], [name <> "-new", name]), else: s
      new = cell(hd(s.names[name]), address)
      new |> Ecto.Changeset.change(inserted_at: noon(day)) |> Repo.update!()
      s
    end
  end

  # What was the directory's is the cell's own from now on.
  defp leave(s, c, day, name) do
    on(name, fn -> Handover.left(day) end)
    s = put_in(s.at[name], :out)
    if s.gone?, do: hear(s, c, name, day), else: s
  end

  defp hear(s, c, name, from),
    do: %{s | own: Map.update(s.own, {name, c.deleted.id}, from, &Enum.min([&1, from], Date))}

  defp delete_reseller(s, c, day) do
    {:ok, _} = Core.delete_reseller(c.deleted, @actor)
    for {name, :out} <- s.at, reduce: %{s | gone?: true}, do: (s -> hear(s, c, name, day))
  end

  defp remove(s, cell) do
    {:ok, _} = Directory.remove_cell(cell.name, @actor)

    drop(0.4)
    s
  end

  # An admin drops days of removed cells, whatever is approved, also while one is joined under another name.
  defp drop(share) do
    for x <- Directory.cells_left_over(),
        chance?(share),
        do: {:ok, _} = Directory.drop_days(x.id, @actor)
  end

  defp accept_claims do
    for x <- Billing.claimed_months(),
        do: {:ok, _} = Billing.accept_months(x.id, Date.to_iso8601(hd(x.months)), @actor)
  end

  ## The end: everybody answers, those that left bill what is theirs

  defp finish(s, c, day) do
    s = Enum.reduce(@cells, s, &if(&2.at[&1] == :removed, do: leave(&2, c, day, &1), else: &2))

    for cell <- Directory.joined_cells(),
        s.at[String.slice(cell.name, 0, 2)] == :out,
        do: {:ok, _} = Directory.remove_cell(cell.name, @actor)

    up = Map.new(@cells, &{&1, true})
    Agent.update(c.now, fn _ -> %{day: day, at: s.at, up: up} end)
    :ok = BillingDays.collect(day)
    accept_claims()
    :ok = BillingDays.collect(day)
    draft(day)

    for month <- @months do
      assert [] =
               for(s <- Source.of_month(month), Source.held?(s), do: {s.cell, s.refused, s.error})

      for name <- @cells, do: left_over(name, s.names[name], month, day)
      on("single", fn -> {:ok, _} = Statements.draft(month, nil, noon(day)) end)
    end

    assert billed(["public" | @cells]) == billed(["single"])
    approve_all()
    assert Repo.all(from s in Statement, where: s.status == "draft") == []
  end

  # An admin of a cell that left bills what its directory did not have whole.
  defp left_over(name, names, month, day) do
    given =
      from s in Source,
        where: s.cell in ^names and s.month == ^month and s.given and not s.elsewhere

    given? = Repo.exists?(given)

    on(name, fn ->
      if Handover.whose(month) == :left and not given?,
        do: {:ok, _} = Statements.draft(month, @actor, noon(day))
    end)
  end

  defp approve_all,
    do:
      for(
        s <- Repo.all(from s in Statement, where: s.status == "draft"),
        do: {:ok, _} = Billing.approve_statement(s, @actor)
      )

  # What each company pays for a month, its customer's discount taken off, without that one's rounding.
  defp billed(schemas) do
    for schema <- schemas,
        s <- on(schema, fn -> Repo.all(Statement) end),
        x <- s.sections,
        reduce: %{} do
      all ->
        off = Decimal.sub(100, s.discount_percent || 0)
        paid = x.total |> Decimal.mult(off) |> Decimal.normalize()
        Map.update(all, {s.month, x.tenant_id}, paid, &Decimal.normalize(Decimal.add(&1, paid)))
    end
  end
end
