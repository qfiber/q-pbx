defmodule QPBX.Directory.BillingLateTest do
  @moduledoc "Days that come late: after an approval, from a cell that was removed, of a deleted reseller; and how often they are asked for (G-7)."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import QPBX.{Fixtures, MadeUpCells}
  alias QPBX.{Billing, Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Billing.{Day, Handover, Source, Statement, Statements}
  alias QPBX.Directory.BillingDays

  @moduletag :capture_log
  @actor {:system, "t"}
  @april ~D[2026-04-01]
  @today ~D[2026-05-02]

  setup do
    {:ok, _} = Core.update_platform_settings(%{billing_currency: "EUR"}, @actor)
    plan = plan_fixture()
    {:ok, _} = Billing.put_prices(plan, %{monthly: "30"}, @actor)
    %{plan: plan}
  end

  defp directory(_) do
    DirectoryNginx.setup_directory()
    :ok
  end

  defp noon(day), do: DateTime.new!(day, ~T[12:30:00])
  defp drafts(day), do: Statements.draft_last_month(noon(day))
  defp source(month \\ @april), do: Repo.one!(from s in Source, where: s.month == ^month)
  defp reseller(c), do: elem(reseller_admin_fixture(%{plan_ids: [c.plan.id]}), 0)

  # Removed, and here again under its old id.
  defp back(cell, day) do
    cell
    |> Repo.reload!()
    |> Ecto.Changeset.change(fingerprint: "x", removed_at: nil, joined_at: noon(day))
    |> Repo.update!()
  end

  # The first days of the questions asked since the last time.
  defp asked(all \\ []) do
    receive do
      {:asked, _, "days", %{"from" => from}} -> asked([from | all])
    after
      0 -> Enum.reverse(all)
    end
  end

  describe "on the directory" do
    setup :directory

    test "a cell whose days were dropped is asked for them again once it is back", c do
      [cell] = joined(%{"a" => holds(month(c.plan, %{}))})
      :ok = BillingDays.collect(@today)
      {:ok, _} = Directory.remove_cell("a", @actor)
      {:ok, %{days: 30}} = Directory.drop_days(cell.id, @actor)
      assert %{given: false, until: nil, refused: nil, elsewhere: true} = source()
      back(cell, ~D[2026-05-03])
      :ok = BillingDays.collect(~D[2026-05-04])
      assert %{given: true, elsewhere: false} = source()
      assert {:ok, [_]} = drafts(~D[2026-05-04])
    end

    test "a company that comes after its reseller's month was approved is on a further statement",
         c do
      r = reseller(c)
      {:ok, _} = Billing.put_discount(r, "10", @actor)
      of = &month(c.plan, %{tenant_name: &1, reseller_id: r.id})
      [_, b] = joined(%{"a" => holds(of.("In a")), "b" => holds(of.("In b"))})
      :ok = Directory.put_reseller_cells(r, ["a", "b"], @actor)
      :ok = BillingDays.collect(~D[2026-04-20])
      {:ok, _} = Directory.remove_cell("b", @actor)
      :ok = BillingDays.collect(@today)
      {:ok, [first]} = drafts(@today)
      refute first.further
      {:ok, first} = Billing.approve_statement(Repo.reload!(first), @actor)

      back(b, ~D[2026-05-03])
      :ok = Directory.put_reseller_cells(r, ["a", "b"], @actor)
      # Set since; the month keeps the discount it was approved with.
      {:ok, _} = Billing.put_discount(r, "50", @actor)
      :ok = BillingDays.collect(~D[2026-05-04])
      assert {:ok, [%{further: true} = more]} = drafts(~D[2026-05-04])
      assert Enum.map(more.sections, & &1.name) == ["In b"]
      assert Decimal.equal?(more.total, "27")
      # Worked out again it is the same one, and the approved one stays as it is.
      assert {:ok, [%{id: id}]} = Billing.draft_statements(@april)
      assert id == more.id
      {:ok, more} = Billing.approve_statement(Repo.reload!(more), @actor)
      assert more.number == first.number + 1
      assert {:ok, []} = Billing.draft_statements(@april)
      assert Repo.reload!(first) == first

      admin = platform_admin_fixture()
      conn = signed_in_conn(build_conn(), admin)
      {:ok, view, _} = live(conn, ~p"/platform/billing/statements?month=2026-04")
      assert has_element?(view, "#statement-#{more.id}", "Further statement")
      refute has_element?(view, "#statement-#{first.id}", "Further statement")
      {:ok, view, _} = live(conn, ~p"/platform/billing/statements/#{more.id}")
      assert has_element?(view, "#further")
      csv = conn |> get(~p"/platform/billing/statements/export?month=2026-04") |> response(200)
      assert [_ | rows] = String.split(csv, "\r\n", trim: true)

      assert Enum.map(rows, &(&1 |> String.split(",") |> List.last())) ==
               ~w(false false true true)

      token = api_token_fixture(Core.scope_for(admin), ["read"])
      conn = put_req_header(build_conn(), "authorization", "Bearer " <> token)
      %{"data" => data} = conn |> get("/v1/billing/statements") |> json_response(200)
      assert Map.new(data, &{&1["id"], &1["further"]}) == %{first.id => false, more.id => true}
    end

    test "a deleted reseller's days are taken for as long as its cell has not heard of it", c do
      r = reseller(c)
      id = Ecto.UUID.generate()
      days = month(c.plan, %{tenant_id: id, reseller_id: r.id}, 0..90)
      [cell] = joined(%{"a" => holds(days)})
      :ok = Directory.put_reseller_cells(r, ["a"], @actor)
      :ok = BillingDays.collect(~D[2026-04-20])
      {:ok, _} = Core.delete_reseller(r, @actor)
      # Cut off since; also under a new id.
      {:ok, _} = Directory.remove_cell("a", @actor)
      {:ok, _} = Directory.release_cell("a", @actor)
      new = cell("a", cell.address)
      :ok = BillingDays.collect(~D[2026-07-03])

      for month <- [@april, ~D[2026-05-01], ~D[2026-06-01]] do
        assert %{given: true, refused: nil} =
                 Repo.get_by!(Source, cell_id: new.id, month: month)

        assert {:ok, [%{customer_name: name}]} =
                 Statements.draft(month, nil, noon(~D[2026-07-03]))

        assert name == r.name
      end
    end

    test "a deleted reseller's days are taken only from the cells it was let into", c do
      r = reseller(c)
      days = month(c.plan, %{reseller_id: r.id})
      [_, b] = joined(%{"a" => holds(days), "b" => holds(month(c.plan, %{reseller_id: r.id}))})
      :ok = Directory.put_reseller_cells(r, ["a"], @actor)
      :ok = BillingDays.collect(~D[2026-04-20])
      {:ok, _} = Core.delete_reseller(r, @actor)
      :ok = BillingDays.collect(@today)
      assert Repo.all(from d in Day, distinct: true, select: d.cell_id) != []
      refute Repo.exists?(from d in Day, where: d.cell_id == ^b.id)
      assert %{refused: "" <> _} = Repo.get_by!(Source, cell_id: b.id, month: @april)
    end

    test "a price set after the approval brings no company onto a further statement, one that comes later is",
         c do
      r = reseller(c)
      unpriced = plan_fixture()
      paid = month(c.plan, %{tenant_name: "Paid", reseller_id: r.id})
      free = month(unpriced, %{tenant_name: "Free", reseller_id: r.id})
      late = month(unpriced, %{tenant_name: "Late", reseller_id: r.id})
      [_, b] = joined(%{"a" => holds(paid ++ free), "b" => holds(late)})
      :ok = Directory.put_reseller_cells(r, ["a", "b"], @actor)
      {:ok, _} = Directory.remove_cell("b", @actor)
      :ok = BillingDays.collect(@today)
      {:ok, [first]} = drafts(@today)
      assert first.free == [hd(free).tenant_id]
      {:ok, _} = Billing.approve_statement(Repo.reload!(first), @actor)

      {:ok, _} = Billing.put_prices(unpriced, %{monthly: "50"}, @actor)
      assert {:ok, []} = Billing.draft_statements(@april)

      back(b, ~D[2026-05-03])
      :ok = Directory.put_reseller_cells(r, ["a", "b"], @actor)
      :ok = BillingDays.collect(~D[2026-05-04])
      assert {:ok, [%{further: true, sections: [%{name: "Late"}]}]} = drafts(~D[2026-05-04])
    end

    test "an older month that waits is asked for once a day, last month every time" do
      odd = %{id: Ecto.UUID.generate()}
      joined(%{"a" => holds(month(odd, %{}, 0..60))})
      :ok = BillingDays.collect(@today)
      asked()
      :ok = BillingDays.collect(@today)
      assert "2026-04-01" in asked()
      :ok = BillingDays.collect(~D[2026-06-10])
      assert "2026-04-01" in asked()
      :ok = BillingDays.collect(~D[2026-06-10])
      questions = asked()
      refute "2026-04-01" in questions
      assert "2026-05-01" in questions
      :ok = BillingDays.collect(~D[2026-06-11])
      assert "2026-04-01" in asked()
    end

    test "a round that takes too long goes on in the next", c do
      [cell] = joined(%{"a" => holds(month(c.plan, %{}, 0..90))})
      cell |> Ecto.Changeset.change(joined_at: noon(~D[2026-04-10])) |> Repo.update!()

      for given <- 1..3 do
        :ok = BillingDays.collect(~D[2026-07-03], 0)
        assert Repo.aggregate(from(s in Source, where: s.given), :count) == given
      end

      one = &(&1 |> QPBX.Directory.BillingDays.Collect.new() |> Oban.insert!())
      assert one.(%{}).id == one.(%{}).id
    end

    test "a cell says since when it is billed here; from before the month before it came only an admin accepts it" do
      since = &%{since: &1, through: &2, days: [], own: [], approved: [], discounts: []}
      answer = fn "days", %{"to" => to} -> since.(~D[2025-01-01], to) end
      [cell] = joined(%{"a" => answer})
      :ok = BillingDays.collect(@today)

      months = fn ->
        Repo.all(from s in Source, where: not s.claimed, order_by: s.month, select: s.month)
      end

      assert months.() == [~D[2026-03-01], @april, ~D[2026-05-01]]

      # Anew: it leaves to the directory what it did not give under its old id either.
      Repo.update_all(from(s in Source, where: s.month == ^~D[2026-03-01]), set: [given: false])
      {:ok, _} = Directory.remove_cell("a", @actor)
      {:ok, _} = Directory.release_cell("a", @actor)
      new = cell("a", cell.address)
      new |> Ecto.Changeset.change(joined_at: noon(~D[2026-07-02])) |> Repo.update!()
      :ok = BillingDays.collect(~D[2026-07-03])
      assert %{given: true} = Repo.get_by!(Source, cell_id: new.id, month: ~D[2026-03-01])
      assert %{claimed: true} = Repo.get_by!(Source, cell_id: new.id, month: ~D[2026-02-01])
      assert [%{months: [~D[2025-01-01] | _]}] = Billing.claimed_months()
    end

    test "removed while it is asked, a cell holds no month and leaves no day", c do
      answer = fn "days", %{"from" => from} = body ->
        if from == "2026-04-08", do: {:ok, _} = Directory.remove_cell("a", @actor)
        holds(month(c.plan, %{})).("days", body)
      end

      joined(%{"a" => answer})
      :ok = BillingDays.collect(@today)
      assert %{elsewhere: true, given: false, until: ~D[2026-04-07], error: nil} = source()
      assert Repo.aggregate(Day, :count) == 7
      assert Enum.count(Directory.cells_left_over()) == 1
    end
  end

  describe "without a directory" do
    # Of one reseller; `own`: which of them its cell bills itself.
    defp record(c, reseller, companies) do
      for {name, own} <- companies do
        days = month(c.plan, %{tenant_name: name, reseller_id: reseller})
        Repo.insert_all(Day, Enum.map(days, &Map.merge(&1, %{reseller_name: "R", own: own})))
      end
    end

    test "a cell that left bills on a further statement what it has not billed yet", c do
      record(c, Ecto.UUID.generate(), [{"Own", true}, {"Theirs", false}])
      :ok = Handover.joined("a", @april)
      {:ok, [s]} = drafts(@today)
      {:ok, _} = Billing.approve_statement(Repo.reload!(s), @actor)
      :ok = Handover.left(~D[2026-05-03])

      csv =
        build_conn()
        |> signed_in_conn(platform_admin_fixture())
        |> get(~p"/platform/billing/statements/export")
        |> response(200)

      assert csv =~ ",amount,further\r\n"

      assert {:ok, [%{further: true, sections: [%{name: "Theirs"}]}]} =
               Statements.draft(@april, @actor, noon(~D[2026-05-04]))
    end

    test "an installation in no directory has one statement a customer and month", c do
      r = Ecto.UUID.generate()
      record(c, r, [{"First", true}])
      {:ok, [s]} = drafts(@today)
      {:ok, _} = Billing.approve_statement(Repo.reload!(s), @actor)
      record(c, r, [{"Late", true}])
      assert {:ok, []} = Billing.draft_statements(@april)
      assert Repo.aggregate(Statement, :count) == 1
    end
  end

  test "one draft a customer and month beside the approved ones" do
    row = %{
      month: @april,
      reseller_id: Ecto.UUID.generate(),
      customer_name: "R",
      currency: "EUR",
      subtotal: Decimal.new(1),
      discount: Decimal.new(0),
      total: Decimal.new(1),
      further: true
    }

    Repo.insert!(struct(Statement, row))
    assert_raise Ecto.ConstraintError, fn -> Repo.insert!(struct(Statement, row)) end
  end
end
