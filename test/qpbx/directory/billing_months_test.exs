defmodule QPBX.Directory.BillingMonthsTest do
  @moduledoc "Who bills a month over several cells when something changes: cells, plans, resellers, discounts, a second asking (G-7)."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import QPBX.{Fixtures, MadeUpCells}
  alias QPBX.{Billing, Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Billing.{Day, Source, Statement, Statements}
  alias QPBX.Directory.{BillingDays, Entry}

  @moduletag :capture_log
  @actor {:system, "t"}
  @april ~D[2026-04-01]
  @today ~D[2026-05-02]

  setup do
    DirectoryNginx.setup_directory()
    {:ok, _} = Core.update_platform_settings(%{billing_currency: "EUR"}, @actor)
    plan = plan_fixture()
    {:ok, _} = Billing.put_prices(plan, %{monthly: "30"}, @actor)
    %{plan: plan}
  end

  defp source(name), do: Repo.get_by!(Source, cell: name, month: @april)
  defp drafts(date), do: Statements.draft_last_month(DateTime.new!(date, ~T[12:30:00]))
  defp count, do: Repo.aggregate(Statement, :count)
  defp totals(statements), do: Enum.map(statements, &Decimal.to_string(&1.total))

  # What a cell answers may change; `:broken`: from the second week on it says nothing.
  defp changing(first) do
    {:ok, held} = Agent.start_link(fn -> first end)

    answer = fn q, body ->
      case {Agent.get(held, & &1), body} do
        {{:broken, _}, %{"from" => "2026-04-08"}} -> {500, "no"}
        {{:broken, holds}, _} -> holds.(q, body)
        {holds, _} -> holds.(q, body)
      end
    end

    {answer, fn next -> Agent.update(held, fn now -> next.(now) end) end}
  end

  test "a cell removed, released and joined anew goes on; months it gave whole stay as they are",
       c do
    id = Ecto.UUID.generate()
    may = for n <- 0..7, do: day(c.plan, Date.add(~D[2026-05-01], n), %{tenant_id: id})
    [old] = joined(%{"a" => holds(month(c.plan, %{tenant_id: id}) ++ may)})
    :ok = BillingDays.collect(~D[2026-05-06])
    {:ok, [s]} = drafts(~D[2026-05-06])
    {:ok, approved} = Billing.approve_statement(Repo.get!(Statement, s.id), @actor)
    {:ok, _} = Directory.remove_cell("a", @actor)
    {:ok, _} = Directory.release_cell("a", @actor)

    # Another name of it is in the index of the new one, as after its first heartbeat.
    new = cell("a", old.address) |> Ecto.Changeset.change(joined_at: ~U[2026-05-07 08:00:00Z])
    new = Repo.update!(new)

    Repo.insert!(%Entry{
      kind: "slug",
      value: "d",
      cell_id: new.id,
      organization_id: id,
      ticket: 1
    })

    :ok = BillingDays.collect(~D[2026-05-10])
    assert %{refused: nil, given: true} = Repo.get_by!(Source, cell_id: new.id, month: @april)

    assert %{refused: nil, until: ~D[2026-05-08]} =
             Repo.get_by!(Source, cell_id: new.id, month: ~D[2026-05-01])

    of = fn cell, month ->
      Repo.aggregate(from(d in Day, where: d.cell_id == ^cell.id and d.day >= ^month), :count)
    end

    assert {of.(old, @april), of.(new, @april)} == {30, 8}
    assert {:ok, []} = drafts(~D[2026-05-10])
    assert Repo.all(Statement) == [approved]
  end

  test "a company the cell bills itself is left out for the whole month, also when it changes late",
       c do
    [mine, theirs] = for name <- ~w(Mine Theirs), do: month(c.plan, %{tenant_name: name})
    id = hd(mine).tenant_id
    {answer, change} = changing(holds(mine ++ theirs))
    joined(%{"a" => answer})
    :ok = BillingDays.collect(~D[2026-04-20])
    assert Repo.aggregate(Day, :count) == 36

    change.(fn _ -> holds(theirs, %{own: [id]}) end)
    :ok = BillingDays.collect(@today)
    assert %{given: true, refused: nil, own: 1} = source("a")
    assert {:ok, [%{customer_name: "Theirs"}]} = drafts(@today)
    refute Repo.exists?(from d in Day, where: d.tenant_id == ^id)

    {:ok, view, _} =
      live(
        signed_in_conn(build_conn(), platform_admin_fixture()),
        ~p"/platform/billing/statements?month=2026-04"
      )

    assert has_element?(view, "#statements-own", "a (1)")
  end

  test "a reseller deleted, or taken out of the cell, during the month is billed for it", c do
    [gone, out] =
      for _ <- 1..2, do: %{plan_ids: [c.plan.id]} |> reseller_admin_fixture() |> elem(0)

    days = for r <- [gone, out], do: month(c.plan, %{reseller_id: r.id})
    joined(%{"a" => holds(List.flatten(days))})
    for r <- [gone, out], do: :ok = Directory.put_reseller_cells(r, ["a"], @actor)
    :ok = BillingDays.collect(~D[2026-04-20])
    {:ok, _} = Core.delete_reseller(gone, @actor)
    :ok = Directory.put_reseller_cells(out, [], @actor)
    :ok = BillingDays.collect(@today)
    assert %{given: true, refused: nil} = source("a")
    assert {:ok, made} = drafts(@today)
    assert made |> Enum.map(& &1.customer_name) |> Enum.sort() == Enum.sort([gone.name, out.name])
    assert totals(made) == ["30.00", "30.00"]
  end

  test "a month that waits for something settled two months later is taken up by itself", c do
    {r, _} = reseller_admin_fixture(%{plan_ids: [c.plan.id]})
    joined(%{"a" => holds(month(c.plan, %{reseller_id: r.id}))})
    :ok = BillingDays.collect(@today)
    assert source("a").refused =~ "of a reseller that may not be in this cell"
    :ok = Directory.put_reseller_cells(r, ["a"], @actor)
    :ok = BillingDays.collect(~D[2026-07-03])
    assert %{given: true, refused: nil} = source("a")
    assert {:ok, [_]} = drafts(~D[2026-07-03])
  end

  test "asked again and silent halfway, a month given whole stays whole; then it is replaced",
       c do
    odd = month(%{id: Ecto.UUID.generate()}, %{tenant_name: "Odd"})
    {answer, change} = changing(holds(month(c.plan, %{}) ++ odd))
    joined(%{"a" => answer})
    :ok = BillingDays.collect(@today)
    {:ok, [_]} = Billing.draft_statements(@april, @actor)

    change.(&{:broken, &1})
    :ok = BillingDays.collect(@today)
    assert %{given: true, until: ~D[2026-04-30], refused: "" <> _, error: "" <> _} = source("a")
    {:ok, [_]} = Billing.draft_statements(@april, @actor)

    # Another company in place of the first: what was given before does not stay beside it.
    change.(fn _ -> holds(month(c.plan, %{tenant_name: "Another"})) end)
    :ok = BillingDays.collect(@today)
    assert %{given: true, refused: nil, error: nil} = source("a")
    assert Repo.aggregate(Day, :count) == 30
    assert {:ok, [%{customer_name: "Another"}]} = drafts(@today)
    assert count() == 1
  end

  test "days that come while a month is worked out are for the next time", c do
    cell = %{id: Ecto.UUID.generate(), name: "a"}
    :ok = Billing.open_cell_months(cell, @april, ~D[2026-04-20])
    days = for d <- month(c.plan, %{}), do: Map.put(d, :reseller_name, nil)
    taken = %{days: days, own: [], refused: nil, whole?: true, moved: [], yielding: []}
    me = self()

    :telemetry.attach(
      "meanwhile",
      [:qpbx, :repo, :query],
      fn _, _, m, _ ->
        if self() == me and m.source == "billing_days" and m.query =~ ~r/^SELECT/ and
             !Process.put(:done, true),
           do: Billing.take_days(cell.id, @april, {@april, ~D[2026-04-30]}, taken)
      end,
      nil
    )

    assert {:ok, []} = Billing.draft_statements(@april, @actor)
    :telemetry.detach("meanwhile")
    assert %{given: true, drafted: false} = source("a")
    assert {:ok, [_]} = drafts(@today)
    assert {:ok, []} = drafts(@today)
  end

  test "worked out again, a month has the discounts of now", c do
    id = Ecto.UUID.generate()
    off = &%{discounts: [%{tenant_id: id, percent: &1}]}
    days = month(c.plan, %{tenant_id: id})
    {answer, change} = changing(holds(days, off.("10")))
    joined(%{"a" => answer})
    :ok = BillingDays.collect(@today)
    assert {:ok, made} = drafts(@today)
    assert totals(made) == ["27.00"]
    change.(fn _ -> holds(days, off.("50")) end)
    :ok = BillingDays.collect(~D[2026-05-03])
    {:ok, made} = Billing.draft_statements(@april)
    assert totals(made) == ["15.00"]
    change.(fn _ -> holds(days) end)
    :ok = BillingDays.collect(~D[2026-05-04])
    {:ok, made} = Billing.draft_statements(@april)
    assert totals(made) == ["30.00"]
  end

  test "a month is read some companies at a time", c do
    given(c, "a", 450)
    me = self()

    :telemetry.attach(
      "rows",
      [:qpbx, :repo, :query],
      fn _, _, m, _ ->
        with {:ok, %{num_rows: n}} <- m.result,
             "billing_days" <- m.source,
             do: send(me, {:rows, n})
      end,
      nil
    )

    {:ok, made} = Billing.draft_statements(@april)
    :telemetry.detach("rows")
    assert length(made) == 450
    assert Enum.max(rows([])) <= 200 * 30
  end

  defp rows(all) do
    receive do
      {:rows, n} -> rows([n | all])
    after
      0 -> all
    end
  end

  # Whole Aprils of `n` companies, without asking.
  defp given(c, name, n) do
    id = Ecto.UUID.generate()
    :ok = Billing.open_cell_months(%{id: id, name: name}, @april, ~D[2026-04-20])
    Repo.update_all(Source, set: [given: true, until: ~D[2026-04-30]])

    Repo.query!(
      """
      INSERT INTO billing_days (tenant_id, day, tenant_name, plan_id, extensions, suspended, cell_id)
      SELECT t.id, d::date, 'Company', $1, 1, false, $2 FROM
        (SELECT gen_random_uuid() id FROM generate_series(1, $3)) t, generate_series(date '2026-04-01', '2026-04-30', '1 day') d
      """,
      [Ecto.UUID.dump!(c.plan.id), Ecto.UUID.dump!(id), n]
    )

    id
  end

  test "a cell has at most 10,000 companies in a month", c do
    id = given(c, "a", 1)

    Repo.query!(
      "INSERT INTO billing_days (tenant_id, day, tenant_name, extensions, suspended, cell_id) SELECT gen_random_uuid(), '2026-04-01', 'More', 1, false, $1 FROM generate_series(1, 9999)",
      [Ecto.UUID.dump!(id)]
    )

    day = c.plan |> day(~D[2026-04-02], %{}) |> Map.put(:reseller_name, nil)
    taken = %{days: [day], own: [], refused: nil, whole?: true, moved: [], yielding: []}
    take = &Billing.take_days(id, @april, {~D[2026-04-02], ~D[2026-04-02]}, %{taken | days: &1})
    assert {:error, "it gives more than 10000 companies" <> _} = take.([day])
    refute Repo.exists?(from d in Day, where: d.tenant_id == ^day.tenant_id)
    assert :ok = take.([])
  end

  test "a removed cell holds no month; its days can be dropped, but for months with something approved",
       c do
    march = ~D[2026-03-01]

    [first, second] =
      for name <- ~w(First Second), do: month(c.plan, %{tenant_name: name}, -31..29)

    odd = month(%{id: Ecto.UUID.generate()}, %{tenant_name: "Odd"})
    [cell] = joined(%{"a" => holds(first ++ second ++ odd, %{since: march})})
    :ok = BillingDays.collect(@today)
    for m <- [march, @april], do: {:ok, _} = Billing.draft_statements(m, @actor)
    s = Repo.get_by!(Statement, customer_name: "First", month: @april)
    {:ok, approved} = Billing.approve_statement(s, @actor)
    assert Directory.cells_left_over() == []
    assert Directory.drop_days(cell.id, @actor) == {:error, :not_found}

    {:ok, _} = Directory.remove_cell("a", @actor)
    assert source("a").refused == nil
    assert {:ok, _} = Billing.draft_statements(@april)

    {:ok, view, _} =
      live(signed_in_conn(build_conn(), platform_admin_fixture()), ~p"/platform/billing")

    assert has_element?(view, "#removed-cell-#{cell.id}", "a")
    assert has_element?(view, "#drop-#{cell.id}[data-confirm*='for 03/2026?']")
    assert has_element?(view, "#drop-#{cell.id}[data-confirm*='billed here: 04/2026.']")
    # Opened before: approved now, March would be billed twice.
    draft = Repo.get_by!(Statement, customer_name: "Second", month: march)
    said = view |> element("#drop-#{cell.id}") |> render_click()
    assert said =~ "The days of 03/2026 are dropped."
    assert said =~ "billed here: 04/2026."
    refute has_element?(view, "#removed-cells")
    assert Billing.approve_statement(draft, @actor) == {:error, :changed}

    assert [%{changes: %{"cell" => "a", "days" => 62, "stay" => ["2026-04-01"]}}] =
             for(a <- Core.list_audit_logs(), a.action == "billing.days_dropped", do: a)

    # The rest of April is billed here, as it is whole.
    assert {:ok, _} = drafts(@today)
    assert [%{customer_name: "Second", month: @april}] = Repo.all(Statement) -- [approved]
    assert %{given: true, elsewhere: false} = source("a")
    assert %{given: false, elsewhere: true} = Repo.get_by!(Source, cell: "a", month: march)
    assert Repo.aggregate(Day, :count) == 60
  end

  test "removed cells' days through the API", c do
    id = given(c, "gone", 2)

    token =
      api_token_fixture(Core.scope_for(platform_admin_fixture()), ["read", "write", "admin"])

    conn = put_req_header(build_conn(), "authorization", "Bearer " <> token)
    path = "/v1/billing/removed-cells"

    assert %{"data" => [%{"id" => ^id, "companies" => 2, "months" => ["2026-04-01"]}]} =
             conn |> get(path) |> json_response(200)

    assert %{"data" => %{"days" => 60, "months" => ["2026-04-01"], "stay" => []}} =
             conn |> delete(path <> "/" <> id) |> json_response(200)

    assert json_response(delete(conn, path <> "/" <> id), 404)
  end

  test "worked out without a cell, the log names it", c do
    joined(%{"a" => holds(month(c.plan, %{})), "silent" => fn _, _ -> {500, "no"} end})
    :ok = BillingDays.collect(@today)
    admin = platform_admin_fixture()
    {:ok, [_]} = Billing.draft_statements(@april, admin)
    logs = for a <- Core.list_audit_logs(), a.action == "billing.drafted_incomplete", do: a
    assert [%{actor_id: id, changes: %{"cells" => ["silent"], "month" => "2026-04-01"}}] = logs
    assert id == admin.id
    # Nothing is missing any more: nothing to log.
    {:ok, _} = Directory.remove_cell("silent", @actor)
    {:ok, [_]} = Billing.draft_statements(@april, admin)
    assert length(for a <- Core.list_audit_logs(), a.action =~ "incomplete", do: a) == 1
  end
end
