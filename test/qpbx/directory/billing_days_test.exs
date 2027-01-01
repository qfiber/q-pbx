defmodule QPBX.Directory.BillingDaysTest do
  @moduledoc "The directory's statements from its cells' days (G-7): honest, lying, silent, older and leaving cells."
  use QPBX.DataCase, async: false
  import QPBX.{Fixtures, MadeUpCells}
  alias QPBX.{Billing, Core, Directory, DirectoryNginx}
  alias QPBX.Billing.{Day, Discount, Source, Statement, Statements}
  alias QPBX.Core.Scope
  alias QPBX.Directory.{BillingDays, Entry}

  @moduletag :capture_log
  @actor {:system, "t"}
  @platform %Scope{kind: :platform}
  @april ~D[2026-04-01]
  @today ~D[2026-05-02]

  setup do
    # Not possible any more once this is a directory.
    own = tenant_fixture(%{name: "Direct"})
    DirectoryNginx.setup_directory()
    {:ok, _} = Core.update_platform_settings(%{billing_currency: "EUR"}, @actor)
    plan = plan_fixture()

    prices = %{
      monthly: "29.99",
      extension_price: "3.33",
      included_extensions: 2,
      included_minutes: 100,
      included_classes: ["local"],
      minute_prices: %{"local" => "0.031", "mobile" => "0.17"}
    }

    {:ok, _} = Billing.put_prices(plan, prices, @actor)
    {r, _} = reseller_admin_fixture(%{plan_ids: [plan.id]})
    %{plan: plan, reseller: r, own: own}
  end

  defp source(name), do: Repo.get_by!(Source, cell: name, month: @april)
  defp noon(date), do: DateTime.new!(date, ~T[12:30:00])
  defp drafts(date \\ @today), do: Statements.draft_last_month(noon(date))
  defp statement(key), do: Repo.get_by(Statement, key)

  defp figures do
    for s <- Billing.list_statements(@platform, month: @april), into: %{} do
      {s.reseller_id || s.tenant_id,
       s
       |> Map.take(~w(customer_name currency sections subtotal discount_percent discount total)a)
       |> :erlang.term_to_binary()
       |> :erlang.binary_to_term()}
    end
  end

  test "a month over two cells is the month of one installation, to the cent", c do
    ids = for _ <- 1..4, do: Ecto.UUID.generate()
    [a, b, d, e] = ids
    t = c.own
    resold = %{reseller_id: c.reseller.id, reseller_name: c.reseller.name}

    row = fn id, name, n, attrs ->
      Map.merge(
        %{
          tenant_id: id,
          tenant_name: name,
          day: Date.add(@april, n),
          plan_id: c.plan.id,
          extensions: 1 + rem(n * 7, 11),
          suspended: false,
          seconds: %{"local" => 397 + n * 13, "mobile" => 59 * n}
        },
        attrs
      )
    end

    days =
      for(n <- 0..29, do: row.(t.id, "Direct", n, %{})) ++
        for(n <- 0..29, do: row.(a, "Alpha", n, Map.put(resold, :suspended, n in 10..12))) ++
        for(n <- 7..29, do: row.(b, "Beta", n, resold)) ++
        for(n <- 0..19, do: row.(d, "Deleted", n, resold)) ++
        for(n <- 0..29, do: row.(e, "Moved", n, if(n < 9, do: %{}, else: resold)))

    for batch <- Enum.chunk_every(days, 500), do: Repo.insert_all(Day, batch)
    {:ok, _} = Billing.put_discount(c.reseller, "7.5", @actor)
    {:ok, _} = Billing.put_discount(t, "3.33", @actor)
    {:ok, _} = drafts()
    one = figures()
    assert map_size(one) == 3

    # What two cells with these companies answer, as a cell does.
    given =
      for from <- Date.range(@april, ~D[2026-04-30], 7),
          day <- Billing.days_for_directory(from, ~D[2026-04-30]).days,
          do: day

    said = Map.take(Billing.days_for_directory(@april, @april), [:discounts])

    Repo.delete_all(Statement)
    Repo.delete_all(Day)
    Repo.delete_all(from d in Discount, where: d.tenant_id == ^t.id)
    {first, second} = Enum.split_with(given, &(&1.tenant_id in [t.id, a, e]))
    joined(%{"a" => holds(first, said), "b" => holds(second)})
    :ok = Directory.put_reseller_cells(c.reseller, ["a", "b"], @actor)

    :ok = BillingDays.collect(@today)
    assert {:ok, [_, _, _]} = drafts()
    assert figures() == one
  end

  test "drafted by itself only once every cell gave every day; the silent and older ones are named",
       c do
    {:ok, open} = Agent.start_link(fn -> false end)
    [direct, late] = for name <- ~w(Direct Late), do: month(c.plan, %{tenant_name: name})

    joined(%{
      "good" => holds(direct),
      "old" => fn _, _ -> {404, "{}"} end,
      "late" => fn q, body ->
        if Agent.get(open, & &1), do: holds(late).(q, body), else: {500, "no"}
      end
    })

    # Nothing of a day that may not be over everywhere yet.
    :ok = BillingDays.collect(~D[2026-05-01])
    assert %{until: ~D[2026-04-29], given: false} = source("good")
    :ok = BillingDays.collect(@today)
    assert %{given: true, error: nil} = source("good")
    assert source("old").error =~ "does not know this question"
    assert {:ok, []} = drafts()
    assert Billing.draft_statements(@april) == {:error, {:cells_missing, ["late", "old"]}}

    # All the same, for an admin who was told.
    {:ok, [made]} = Billing.draft_statements(@april, @actor)
    assert made.customer_name == "Direct"
    {:ok, approved} = Billing.approve_statement(statement(id: made.id), @actor)

    # Removed, an older cell bills the month itself; the late one comes in by itself.
    {:ok, _} = Directory.remove_cell("old", @actor)
    assert source("old").elsewhere
    assert {:ok, []} = drafts(~D[2026-05-20])
    Agent.update(open, fn _ -> true end)
    :ok = BillingDays.collect(~D[2026-05-20])
    assert {:ok, [_]} = drafts(~D[2026-05-20])
    assert statement(customer_name: "Late")
    assert statement(id: made.id) == approved
    assert {:ok, []} = drafts(~D[2026-05-21])
  end

  test "an approved statement never changes, whatever a cell gives later", c do
    days = month(c.plan, %{tenant_name: "First"})
    {:ok, held} = Agent.start_link(fn -> days end)
    [a] = joined(%{"a" => fn q, body -> holds(Agent.get(held, & &1)).(q, body) end})
    :ok = BillingDays.collect(@today)
    {:ok, [s]} = drafts()
    {:ok, approved} = Billing.approve_statement(statement(id: s.id), @actor)

    Agent.update(held, fn days -> Enum.map(days, &%{&1 | extensions: 90}) end)
    Repo.update_all(Source, set: [until: nil, given: false])
    :ok = BillingDays.collect(@today)
    assert Repo.get_by!(Day, cell_id: a.id, day: @april).extensions == 90
    {:ok, _} = drafts()
    assert statement(id: s.id) == approved
  end

  test "a cell bills only its own companies, for resellers in it, on the directory's plans", c do
    mine = Ecto.UUID.generate()
    {other, _} = reseller_admin_fixture()
    own = c.own
    {:ok, _} = Billing.put_discount(c.reseller, "10", @actor)

    claimed = Ecto.UUID.generate()

    lies = [
      month(c.plan, %{tenant_id: mine, tenant_name: "Taken"}),
      month(c.plan, %{tenant_id: own.id, tenant_name: "Directory's"}),
      month(c.plan, %{tenant_id: claimed, tenant_name: "Claimed"}),
      month(c.plan, %{reseller_id: other.id, tenant_name: "Foreign"}),
      month(%{id: Ecto.UUID.generate()}, %{tenant_name: "Unknown"}),
      month(c.plan, %{reseller_id: c.reseller.id, tenant_name: "Honest"})
    ]

    Repo.insert_all(Day, [
      %{
        tenant_id: own.id,
        tenant_name: "Own",
        plan_id: nil,
        day: @april,
        extensions: 0,
        suspended: false
      }
    ])

    [a, _b] =
      joined(%{
        "a" => holds(month(c.plan, %{tenant_id: mine, tenant_name: "Mine"})),
        # That discount is not the cell's to say.
        "b" =>
          holds(List.flatten(lies), %{discounts: [%{tenant_id: c.reseller.id, percent: "100"}]})
      })

    Repo.insert!(%Entry{
      kind: "slug",
      value: "claimed",
      cell_id: a.id,
      organization_id: claimed,
      ticket: 1
    })

    :ok = Directory.put_reseller_cells(c.reseller, ["a", "b"], @actor)
    :ok = BillingDays.collect(@today)

    assert %{given: true, refused: refused} = source("b")
    assert refused =~ "in another cell: Claimed, Directory's, Taken"
    assert refused =~ "of a reseller that may not be in this cell: Foreign"
    assert refused =~ "on a plan the directory does not have: Unknown"
    assert source("a").refused == nil
    assert Repo.get_by!(Day, tenant_id: mine, day: @april).tenant_name == "Mine"

    assert {:ok, []} = drafts()
    {:ok, made} = Billing.draft_statements(@april, @actor)

    assert made |> Enum.map(& &1.customer_name) |> Enum.sort() ==
             Enum.sort(["Mine", c.reseller.name])

    # The reseller's discount is the directory's.
    assert Decimal.equal?(statement(reseller_id: c.reseller.id).discount_percent, 10)

    # Settled, the month is asked for again.
    :ok = Directory.put_reseller_cells(other, ["b"], @actor)
    :ok = BillingDays.collect(@today)
    refute source("b").refused =~ "Foreign"
    assert Repo.get_by!(Day, tenant_name: "Foreign", day: @april).reseller_name == other.name
  end

  test "an answer out of its ranges is refused whole, and holds up no other cell", c do
    bad = fn attrs -> holds([day(c.plan, @april, attrs)]) end
    top = &holds([], &1)
    off = &top.(%{discounts: [%{tenant_id: Ecto.UUID.generate(), percent: &1}]})

    broken = %{
      "id" => bad.(%{tenant_id: "x"}),
      "seconds" => bad.(%{seconds: %{"local" => 86_400 * 10_000 + 1}}),
      "half" => bad.(%{seconds: %{"local" => 1.5}}),
      "minus" => bad.(%{seconds: %{"local" => -1}}),
      "class" => bad.(%{seconds: %{<<0>> => 1}}),
      "extensions" => bad.(%{extensions: 100_001}),
      "discount" => off.("100.01"),
      "exponent" => off.("1e999999999"),
      "negative" => off.("-5"),
      "own" => top.(%{own: ["x"]}),
      "many" => top.(%{own: List.duplicate(Ecto.UUID.generate(), 10_001)}),
      "suspended" => bad.(%{suspended: "no"}),
      "other-day" => fn _, _ ->
        Map.merge(top.(%{}).("days", %{"from" => "2026-04-01", "to" => "2026-04-01"}), %{
          days: [day(c.plan, ~D[2026-03-31], %{})]
        })
      end,
      "ahead" => top.(%{through: ~D[2026-05-01]}),
      "since" => top.(%{since: ~D[2026-04-02]}),
      "future" => top.(%{since: ~D[2999-01-01]}),
      "approved" => top.(%{approved: [%{month: @april, tenant_id: "x"}]}),
      "empty" => fn _, _ -> %{} end,
      "text" => fn _, _ -> {200, "<html>"} end
    }

    lazy = fn _, %{"from" => from} ->
      %{
        since: @april,
        through: from |> Date.from_iso8601!() |> Date.add(-1),
        days: [],
        own: [],
        approved: [],
        discounts: []
      }
    end

    joined(broken |> Map.put("lazy", lazy) |> Map.put("zgood", holds(month(c.plan, %{}))))
    :ok = BillingDays.collect(@today)

    for {name, _} <- broken do
      assert %{given: false, error: "" <> _} = source(name), name
    end

    assert source("lazy").error =~ "did not give the days from 2026-04-01"
    assert %{given: true, error: nil} = source("zgood")
    assert Repo.aggregate(from(d in Day, where: d.tenant_name == "Dental"), :count) == 30
  end

  test "a name with anything in it is kept as text, one line, cut", c do
    name = "<b>" <> <<0>> <> "\n" <> String.duplicate("n", 400)
    joined(%{"a" => holds([day(c.plan, @april, %{tenant_name: name})])})
    :ok = BillingDays.collect(@today)
    assert %{tenant_name: "<b> nnn" <> _ = kept} = Repo.get_by!(Day, day: @april)
    assert String.length(kept) <= 255
  end

  describe "a company that moved" do
    # Its days 0 to 11 in a, with the first half of the 11th; from the 11th on in b.
    defp split(c, more \\ %{}) do
      attrs = Map.merge(%{tenant_id: c.own.id, tenant_name: "Direct"}, more)
      whole = month(c.plan, attrs)
      {before, later} = Enum.split(whole, 10)
      half = month(c.plan, Map.put(attrs, :seconds, %{"local" => 20}), 10..10)
      {whole, before ++ half, later}
    end

    defp moved(id, from, to, at) do
      cell = &Repo.get_by!(Directory.Cell, name: &1).id

      Repo.insert!(%Directory.Move{
        organization_id: id,
        from_cell_id: cell.(from),
        to_cell_id: cell.(to),
        state: "moved",
        moved_at: at
      })
    end

    defp days_in do
      for d <- Repo.all(from d in Day, order_by: d.day), into: %{} do
        {d.day.day, {Repo.get!(Directory.Cell, d.cell_id).name, d.seconds["local"]}}
      end
    end

    test "has one statement, the same as if it had not, whichever cell is asked first", c do
      {whole, old, new} = split(c)
      percent = &%{discounts: [%{tenant_id: c.own.id, percent: &1}]}
      joined(%{"a" => holds(whole, percent.("10"))})
      :ok = BillingDays.collect(@today)
      {:ok, [_]} = drafts()
      one = figures()

      for {from, to} <- [{"b", "d"}, {"f", "e"}] do
        Repo.delete_all(Statement)
        Repo.delete_all(Day)
        Repo.delete_all(Source)
        Repo.delete_all(Directory.Move)
        Repo.update_all(Directory.Cell, set: [removed_at: ~U[2026-04-30 00:00:00Z]])
        # The old cell still says the discount it had.
        joined(%{from => holds(old, percent.("3")), to => holds(new, percent.("10"))})
        moved(c.own.id, from, to, ~U[2026-04-11 09:00:00Z])

        # The second time around changes nothing.
        for _ <- 1..2 do
          :ok = BillingDays.collect(@today)
          assert source(from).given and source(to).given
          assert source(from).refused == nil and source(to).refused == nil
          assert source(from).behind == [] and source(to).behind == []
          days = days_in()
          assert map_size(days) == 30
          assert {days[10], days[11], days[12]} == {{from, 61}, {to, 61}, {to, 61}}
          Repo.update_all(Source, set: [given: false, until: nil])
        end

        Repo.update_all(Source, set: [given: true])
        assert {:ok, [_]} = Billing.draft_statements(@april)
        assert figures() == one
      end
    end

    test "back again: each day from the cell it was in at its end; a cell it was never in gives none",
         c do
      attrs = %{tenant_id: c.own.id, tenant_name: "Direct"}
      here = &month(c.plan, Map.put(attrs, :seconds, %{"local" => &1}), &2)

      joined(%{
        "a" => holds(here.(1, 0..9) ++ here.(1, 20..29)),
        "b" => holds(here.(2, 9..20)),
        "d" => holds(here.(3, 0..29))
      })

      moved(c.own.id, "a", "b", ~U[2026-04-10 09:00:00Z])
      moved(c.own.id, "b", "a", ~U[2026-04-21 09:00:00Z])
      :ok = BillingDays.collect(@today)
      days = days_in()

      assert for(n <- [9, 10, 20, 21, 30], do: days[n]) ==
               [{"a", 1}, {"b", 2}, {"b", 2}, {"a", 1}, {"a", 1}]

      assert source("d").refused =~ "in another cell: Direct"
    end

    test "after the month: its discount is the one of the cell it is in, also once the old one has no more of it",
         c do
      whole = month(c.plan, %{tenant_id: c.own.id, tenant_name: "Direct"})
      has = %{discounts: [%{tenant_id: c.own.id, percent: "10"}]}
      joined(%{"a" => holds(whole), "b" => holds([], has)})
      moved(c.own.id, "a", "b", ~U[2026-05-01 09:00:00Z])
      :ok = BillingDays.collect(@today)
      assert {:ok, [%{discount_percent: percent}]} = drafts()
      assert Decimal.equal?(percent, 10)
    end
  end

  describe "in the middle of a month" do
    test "joined: the whole month, but not what the cell approved; earlier months are its own",
         c do
      [billed, not_billed] = for name <- ~w(Billed Not), do: month(c.plan, %{tenant_name: name})
      sold = month(c.plan, %{tenant_name: "Sold", reseller_id: c.reseller.id})
      else_sold = month(c.plan, %{tenant_name: "Else", reseller_id: c.reseller.id})

      approved =
        for [%{tenant_id: id} | _] <- [billed, sold], do: %{month: @april, tenant_id: id}

      joined(%{
        "a" => holds(billed ++ not_billed ++ sold, %{approved: approved}),
        "b" => holds(else_sold)
      })

      :ok = Directory.put_reseller_cells(c.reseller, ["a", "b"], @actor)
      :ok = BillingDays.collect(@today)
      {:ok, made} = drafts()

      assert made |> Enum.map(& &1.customer_name) |> Enum.sort() ==
               Enum.sort(["Not", c.reseller.name])

      # The reseller's companies in the other cell are on no statement of the first.
      assert [%{name: "Else"}] = statement(reseller_id: c.reseller.id).sections
    end

    test "joined after it was over, or by its own word later: the month is not asked for", c do
      later = fn _, body -> holds(month(c.plan, %{}), %{since: ~D[2026-05-01]}).("days", body) end
      joined(%{"a" => later})
      :ok = BillingDays.collect(@today)
      assert %{elsewhere: true, until: nil} = source("a")
      assert {:ok, []} = drafts()
      refute Repo.exists?(from d in Day, where: d.tenant_name == "Dental")
    end

    test "removed: what it gave whole is billed here, the rest in the cell; back again, all here",
         c do
      days = month(c.plan, %{})
      [cell] = joined(%{"a" => holds(days)})
      :ok = BillingDays.collect(~D[2026-04-20])
      assert %{until: ~D[2026-04-18]} = source("a")
      {:ok, _} = Directory.remove_cell("a", @actor)
      :ok = BillingDays.collect(@today)
      assert {:ok, []} = drafts()
      assert Billing.list_statements(@platform, month: @april) == []

      # Never told that it was removed, the cell did not bill it either.
      cell
      |> Repo.reload!()
      |> Ecto.Changeset.change(
        removed_at: nil,
        fingerprint: "a",
        joined_at: ~U[2026-05-03 08:00:00Z]
      )
      |> Repo.update!()

      :ok = BillingDays.collect(~D[2026-05-05])
      assert {:ok, [_]} = drafts(~D[2026-05-05])

      # What it gave whole stays the directory's.
      {:ok, _} = Directory.remove_cell("a", @actor)
      refute source("a").elsewhere
      assert {:ok, [_]} = Billing.draft_statements(@april)
    end
  end
end
