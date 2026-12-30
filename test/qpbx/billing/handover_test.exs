defmodule QPBX.Billing.HandoverTest do
  @moduledoc "In a cell: which months its directory bills, and the days it gives it (G-7)."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Billing, Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Billing.{Day, Handover, Statement, Statements}

  @actor {:system, "t"}
  @april ~D[2026-04-01]
  @may_2 ~U[2026-05-02 12:30:00Z]
  @draft "/v1/billing/statements/draft"

  setup do
    {:ok, _} = Core.update_platform_settings(%{billing_currency: "EUR"}, @actor)
    plan = plan_fixture()
    {:ok, _} = Billing.put_prices(plan, %{monthly: "30"}, @actor)
    t = tenant_fixture(%{name: "Direct", plan_id: plan.id})
    days(t, 0..29)
    %{plan: plan, tenant: t}
  end

  defp days(t, range) do
    rows =
      for n <- range do
        %{
          tenant_id: t.id,
          tenant_name: t.name,
          plan_id: t.plan_id,
          day: Date.add(@april, n),
          extensions: 1,
          suspended: false
        }
      end

    Repo.insert_all(Day, rows)
  end

  # Joining asks as a cell and is answered as the directory.
  defmodule Joining do
    @moduledoc false
    @behaviour Plug

    @impl true
    def init(opts), do: opts

    @impl true
    def call(conn, opts) do
      config = Application.get_env(:qpbx, Directory)
      Application.put_env(:qpbx, Directory, Keyword.put(config, :enabled, true))
      conn = DirectoryNginx.call(conn, opts)
      DirectoryNginx.cell()
      conn
    end
  end

  test "nobody's months but its own without a directory", c do
    assert Billing.whose_month(@april) == nil
    assert {:ok, [_]} = Statements.draft_last_month(@may_2)
    assert {:ok, []} = Statements.draft_last_month(@may_2)
    {:ok, view, _} = live(signed_in_conn(c.conn, platform_admin_fixture()), page())
    assert has_element?(view, "#draft")

    for id <- ~w(elsewhere left held in-cells),
        do: refute(has_element?(view, "#statements-#{id}"))
  end

  defp page, do: ~p"/platform/billing/statements?month=2026-04"

  test "joining and leaving hand over the month they fall in" do
    DirectoryNginx.setup_directory()
    cell = %{name: "here", address: "https://here.example.test"}
    {:ok, _, token} = Directory.invite_cell(cell, @actor)
    address = DirectoryNginx.start(Joining, verify: :verify_peer, fail_if_no_peer_cert: false)
    {:ok, _} = Directory.join(address, token, @actor)
    month = Date.beginning_of_month(Date.utc_today())
    before = Date.shift(month, month: -1)
    assert Billing.directory_since() == month
    assert {Billing.whose_month(before), Billing.whose_month(month)} == {nil, :directory}
    {:ok, _} = Directory.leave(@actor)
    assert {Billing.directory_since(), Billing.whose_month(month)} == {nil, nil}
  end

  test "from the month it joined in to the one before it left in; back again, from there on" do
    :ok = Handover.joined("a", ~D[2026-02-14])
    whose = fn -> Enum.map(1..6, &Billing.whose_month(Date.new!(2026, &1, 1))) end
    d = :directory
    assert whose.() == [nil, d, d, d, d, d]
    :ok = Handover.left(~D[2026-04-20])
    assert whose.() == [nil, :left, :left, nil, nil, nil]
    # Back in the month it left in: nothing was billed here in between.
    :ok = Handover.joined("a", ~D[2026-04-25])
    assert whose.() == [nil, d, d, d, d, d]
    :ok = Handover.left(~D[2026-04-26])
    :ok = Handover.joined("a", ~D[2026-06-01])

    # What the first stay's months were billed by is not forgotten by the next, nor by another directory.
    assert whose.() == [nil, :left, :left, nil, nil, d]
    :ok = Handover.left(~D[2026-06-02])
    :ok = Handover.joined("b", ~D[2026-06-02])
    assert whose.() == [nil, :left, :left, nil, nil, d]
    assert Billing.directory_since() == ~D[2026-06-01]
  end

  test "a month of the directory is not worked out nor approved here; older ones are", c do
    {:ok, [_]} = Billing.draft_statements(@april)
    :ok = Handover.joined("a", ~D[2026-04-10])
    assert {:ok, []} = Statements.draft_last_month(@may_2)
    assert Billing.draft_statements(@april, @actor) == {:error, :directory}
    s = Repo.one!(Statement)
    assert Billing.approve_statement(s, @actor) == {:error, :directory}
    platform = signed_in_conn(c.conn, platform_admin_fixture())
    {:ok, view, _} = live(platform, page())
    assert has_element?(view, "#statements-elsewhere", "04/2026")
    refute has_element?(view, "#draft")
    {_, radmin} = reseller_admin_fixture()
    {:ok, resold, _} = live(signed_in_conn(build_conn(), radmin), ~p"/reseller/statements")
    assert has_element?(resold, "#statements-elsewhere", "04/2026")
    # Those from before stay as they are.
    assert has_element?(view, "a[href='/platform/billing/statements/#{s.id}']")
    assert {409, "set_by_directory"} = drafted(%{month: "2026-04-01", anyway: true})

    :ok = Handover.left(~D[2026-05-03])
    assert {:ok, []} = Statements.draft_last_month(@may_2)
    assert {422, "was_in_directory"} = drafted(%{month: "2026-04-01"})
    {:ok, view, _} = live(platform, page())
    assert has_element?(view, "#statements-left")
    assert has_element?(view, "#draft[data-confirm]")
    assert view |> element("#draft") |> render_click() =~ "30.00 EUR"
    assert {204, _} = drafted(%{month: "2026-04-01", anyway: true})
  end

  defp drafted(body) do
    token =
      api_token_fixture(Core.scope_for(platform_admin_fixture()), ["read", "write", "admin"])

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/json")
      |> post(@draft, Jason.encode!(body))

    code = if conn.status != 204, do: json_response(conn, conn.status)["error"]["code"]
    {conn.status, code}
  end

  test "left and in another directory in the same days: the last month is not billed twice" do
    :ok = Handover.joined("a", @april)
    :ok = Handover.left(~D[2026-05-02])
    :ok = Handover.joined("b", ~D[2026-05-02])
    assert Billing.whose_month(@april) == :left
    assert {:ok, []} = Statements.draft_last_month(@may_2)
    assert Billing.draft_statements(@april) == {:error, :was_in_directory}
  end

  test "it left in the middle of a month: that one is billed here by itself" do
    :ok = Handover.joined("a", ~D[2026-03-10])
    :ok = Handover.left(~D[2026-04-20])
    assert {:ok, [_]} = Statements.draft_last_month(@may_2)
  end

  test "the days it gives: whole, over, on plans that can be billed, with a direct one's discount",
       c do
    for n <- 1..2, do: days(tenant_fixture(%{name: "T#{n}", plan_id: c.plan.id}), 0..29)
    # Without a plan nothing is billed.
    days(tenant_fixture(%{name: "Free"}) |> Map.put(:plan_id, nil), 0..29)
    {:ok, _} = Billing.put_discount(c.tenant, "7.50", @actor)
    :ok = Handover.joined("a", ~D[2026-04-10])
    ask = &Handover.answer(@april, &1, &2, &3)

    assert %{since: @april, through: ~D[2026-04-07], days: week, approved: []} =
             ask.(~D[2026-04-30], ~D[2026-05-02], 1000)

    assert length(week) == 21
    id = c.tenant.id

    assert %{discounts: [%{tenant_id: ^id, percent: "7.5"}], own: []} =
             ask.(@april, ~D[2026-05-02], 9)

    # Nothing of a day that is not over in every time zone, and never half a day.
    assert %{through: ~D[2026-04-03]} = ask.(~D[2026-04-30], ~D[2026-04-05], 1000)

    assert %{through: ~D[2026-04-02], days: [_, _, _, _, _, _]} =
             ask.(~D[2026-04-30], ~D[2026-05-02], 8)

    assert %{through: ~D[2026-03-31], days: []} = ask.(~D[2026-03-31], ~D[2026-05-02], 1000)

    {:ok, _} = Handover.left(~D[2026-05-01]) |> then(&{&1, nil})
    {:ok, [_ | _]} = Billing.draft_statements(@april, @actor)
    s = Repo.get_by!(Statement, tenant_id: c.tenant.id)
    {:ok, _} = Billing.approve_statement(s, @actor)

    assert %{approved: [%{month: @april, tenant_id: ^id}]} =
             ask.(~D[2026-04-30], ~D[2026-05-02], 9)
  end

  describe "companies on plans or under resellers of the cell's own" do
    test "each day says so, and a deleted reseller's from the month after", c do
      later = plan_fixture()
      {r, _} = reseller_admin_fixture(%{plan_ids: [later.id]})
      own = &Repo.get_by!(Day, tenant_id: &1.id, day: &2).own
      noon = &DateTime.new!(&1, ~T[12:00:00])
      sold = tenant_fixture(%{name: "Sold", plan_id: later.id, reseller_id: r.id})
      Repo.update_all(from(p in Core.Plan, where: p.id == ^later.id), set: [from_directory: true])
      day = ~D[2026-06-10]
      :ok = Day.record(noon.(day))
      assert {own.(c.tenant, day), own.(sold, day)} == {true, true}

      set = &Repo.update_all(from(x in Core.Reseller, where: x.id == ^r.id), set: &1)
      set.(from_directory: true)
      :ok = Day.record(noon.(day))
      refute own.(sold, day)
      set.(directory_removed_at: noon.(day))
      for d <- [~D[2026-06-30], ~D[2026-07-01]], do: :ok = Day.record(noon.(d))
      assert {own.(sold, ~D[2026-06-30]), own.(sold, ~D[2026-07-01])} == {false, true}
    end

    test "are billed here for the whole month and named to the directory, however often asked",
         c do
      # The plan was the cell's own on one day only, after the directory had days already.
      other = tenant_fixture(%{name: "Changed", plan_id: c.plan.id})
      days(other, 0..29)
      :ok = Handover.joined("a", ~D[2026-04-10])
      ask = &Handover.answer(@april, ~D[2026-04-30], &1)
      assert %{own: [], days: [_ | _] = before} = ask.(~D[2026-04-12])
      assert length(before) == 14
      {id, today} = {other.id, ~D[2026-04-20]}
      Repo.update_all(from(d in Day, where: [tenant_id: ^id, day: ^today]), set: [own: true])

      for today <- [~D[2026-04-22], @may_2 |> DateTime.to_date(), ~D[2026-07-01]] do
        assert %{own: [^id], days: days} = ask.(today)
        assert days |> Enum.map(& &1.tenant_id) |> Enum.uniq() == [c.tenant.id]
      end

      assert {:ok, [%{tenant_id: ^id, total: total}]} = Statements.draft_last_month(@may_2)
      assert Decimal.equal?(total, 30)
      assert {:ok, []} = Statements.draft_last_month(@may_2)

      platform = signed_in_conn(c.conn, platform_admin_fixture())
      {:ok, view, _} = live(platform, page())
      assert has_element?(view, "#statements-elsewhere", "on a plan or under a reseller")
      assert view |> element("#draft") |> render_click() =~ "Changed"
      assert [s] = Repo.all(Statement)
      {:ok, _} = Billing.approve_statement(s, @actor)
      # The directory never had them: nothing to take back there.
      assert %{approved: []} = ask.(~D[2026-05-02])
    end
  end

  describe "over HTTPS, asked by its directory" do
    setup do
      DirectoryNginx.setup_directory()
      DirectoryNginx.join()
      cell = Repo.one!(Directory.Cell)
      %{cell: %{cell | address: Directory.membership().address}}
    end

    test "the months its directory refused are its own, once an admin confirms it", c do
      :ok = Handover.joined("a", @april)
      ask = &Directory.Questions.ask_cell(c.cell, "days", &1)
      range = %{from: "2026-06-01", to: "2026-05-31"}
      assert {:ok, %{since: @april}} = ask.(range)
      assert Billing.draft_statements(@april, @actor) == {:error, :directory}

      for _ <- 1..2,
          do: {:ok, %{since: ~D[2026-06-01]}} = ask.(Map.put(range, :own_before, "2026-06-01"))

      assert Repo.aggregate(Handover, :count) == 2
      assert Billing.whose_month(~D[2026-06-01]) == :directory
      assert Billing.draft_statements(@april) == {:error, :was_in_directory}
      assert {:ok, [_]} = Billing.draft_statements(@april, @actor)
      assert {:error, _} = ask.(Map.put(range, :own_before, "x"))
    end

    test "its days, as the directory reads them", c do
      ask = &Directory.Questions.ask_cell(c.cell, "days", &1)

      assert {:ok, %{through: ~D[2026-04-07], days: days}} =
               ask.(%{from: "2026-04-01", to: "2026-04-30"})

      assert length(days) == 7
      assert %{tenant_name: "Direct", extensions: 1, day: %Date{}} = hd(days)

      certificate =
        Directory.X509.issue(
          "Q-PBX directory questions",
          Directory.X509.public(Directory.X509.new_key()),
          Directory.Authority.get().private_key
        )

      asking = put_req_header(c.conn, "x-cell-certificate", DirectoryNginx.escaped(certificate))

      for body <- [%{}, %{from: "x", to: "2026-04-30"}, %{from: %{a: 1}, to: "2026-04-30"}],
          do: assert(asking |> post("/cell/days", body) |> json_response(422))

      assert post(c.conn, "/cell/days", %{from: "2026-04-01", to: "2026-04-30"}).status == 404
    end
  end

  describe "on the directory" do
    test "the page and the API name what is missing; worked out anyway when told", c do
      DirectoryNginx.setup_directory()
      cell = %{id: Ecto.UUID.generate(), name: "north"}
      :ok = Billing.open_cell_months(cell, @april, ~D[2026-04-20])
      :ok = Billing.cell_gave_none(cell.id, "timeout")
      gone = %{id: Ecto.UUID.generate(), name: "south"}
      :ok = Billing.open_cell_months(gone, @april, ~D[2026-04-20])
      :ok = Billing.cell_gone(gone.id)

      platform = signed_in_conn(c.conn, platform_admin_fixture())
      {:ok, view, _} = live(platform, page())
      assert has_element?(view, "#held-north", "gave no days yet")
      assert has_element?(view, "#held-north", "timeout")
      assert has_element?(view, "#statements-in-cells", "south")
      assert has_element?(view, "#draft[data-confirm]")
      assert {422, "cells_missing"} = drafted(%{month: "2026-04-01"})
      # What the page did not say cannot be confirmed.
      assert render_click(view, "draft", %{}) =~ "north did not give all"
      assert view |> element("#draft") |> render_click() =~ "30.00 EUR"
    end
  end
end
