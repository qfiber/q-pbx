defmodule QPBX.Directory.BillingClaimsTest do
  @moduledoc "Months a cell says are billed here from before it was known: an admin accepts or refuses them (G-7)."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import QPBX.{Fixtures, MadeUpCells}
  alias QPBX.{Billing, Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Billing.{Day, Source, Statement, Statements}
  alias QPBX.Directory.BillingDays

  @moduletag :capture_log
  @actor {:system, "t"}
  @april ~D[2026-04-01]
  @may ~D[2026-05-01]
  @page "/platform/billing/statements?month=2026-06"

  # A cell removed on 20 April and invited anew under another name in July, which was billed here since April; another
  # one gave all it has.
  setup do
    DirectoryNginx.setup_directory()
    {:ok, _} = Core.update_platform_settings(%{billing_currency: "EUR"}, @actor)
    plan = plan_fixture()
    {:ok, _} = Billing.put_prices(plan, %{monthly: "30"}, @actor)

    [a, _] =
      joined(%{
        "a" => holds(month(plan, %{tenant_name: "Moved"}, 0..120)),
        "b" => holds(month(plan, %{tenant_name: "Other"}, 0..120))
      })

    :ok = BillingDays.collect(~D[2026-04-20])
    {:ok, _} = Directory.remove_cell("a", @actor)
    {:ok, _} = Directory.release_cell("a", @actor)
    at = ~U[2026-07-05 08:00:00Z]

    new =
      "new"
      |> cell(a.address)
      |> Ecto.Changeset.change(inserted_at: at, joined_at: at)
      |> Repo.update!()

    :ok = BillingDays.collect(~D[2026-07-06])
    draft()
    asked()
    {:ok, view, _} = live(signed_in_conn(build_conn(), platform_admin_fixture()), @page)
    %{cell: new, view: view}
  end

  defp draft, do: {:ok, _} = Statements.draft_last_month(~U[2026-07-06 12:30:00Z])

  defp billed do
    for(s <- Repo.all(Statement), do: {s.month, s.customer_name}) |> Enum.sort()
  end

  # The questions asked since the last time, by the name in the address.
  defp asked(all \\ []) do
    receive do
      {:asked, name, "days", body} -> asked([{name, body} | all])
    after
      0 -> Enum.reverse(all)
    end
  end

  defp audited(action),
    do: for(a <- Core.list_audit_logs(), a.action == action, do: a.changes)

  test "nobody bills them until then, and they hold up no other month", c do
    assert Billing.claimed_months() == [%{id: c.cell.id, name: "new", months: [@april, @may]}]
    june = ~D[2026-06-01]

    assert billed() == [
             {@april, "Other"},
             {@may, "Other"},
             {june, "Moved"},
             {june, "Other"}
           ]

    assert has_element?(c.view, "#claim-#{c.cell.id}", "04/2026, 05/2026")
    # Asked again, nothing changes, and nothing is new for a draft.
    :ok = BillingDays.collect(~D[2026-07-06])

    refute Enum.any?(asked(), fn {name, body} -> name == "a" and body["from"] < "2026-06-01" end)

    assert [%{months: [@april, @may]}] = Billing.claimed_months()
    assert Source.due() == []
    # Removed, there is nothing to decide about; back again, there is.
    {:ok, _} = Directory.remove_cell("new", @actor)
    assert Billing.claimed_months() == []

    c.cell
    |> Repo.reload!()
    |> Ecto.Changeset.change(removed_at: nil, fingerprint: "x")
    |> Repo.update!()

    :ok = BillingDays.collect(~D[2026-07-06])
    assert [%{months: [@april, @may]}] = Billing.claimed_months()
  end

  test "accepted, they are asked for and billed here", c do
    c.view |> element("#claim-#{c.cell.id} button", "Accept") |> render_click()
    refute has_element?(c.view, "#claim-#{c.cell.id}")

    assert audited("billing.months_accepted") == [
             %{"cell" => "new", "months" => ["2026-04-01", "2026-05-01"]}
           ]

    assert Billing.draft_statements(@april) == {:error, {:cells_missing, ["new"]}}
    :ok = BillingDays.collect(~D[2026-07-06])
    draft()
    assert [{@april, "Moved"}, {@april, "Other"}, {@may, "Moved"}, {@may, "Other"} | _] = billed()
    assert Billing.claimed_months() == []
  end

  # Under its first name the cell had given April whole, which is a draft.
  defp whole_april do
    old = Repo.get_by!(Source, cell: "a", month: @april)

    plan_id =
      Repo.one!(from d in Day, where: d.cell_id == ^old.cell_id, select: d.plan_id, limit: 1)

    id = Repo.one!(from d in Day, where: d.cell_id == ^old.cell_id, select: d.tenant_id, limit: 1)
    Repo.delete_all(from d in Day, where: d.cell_id == ^old.cell_id)

    Repo.insert_all(
      Day,
      for n <- 0..29 do
        %{
          tenant_id: id,
          day: Date.add(@april, n),
          tenant_name: "Moved",
          plan_id: plan_id,
          extensions: 3
        }
        |> Map.merge(%{suspended: false, cell_id: old.cell_id})
      end
    )

    old
    |> Ecto.Changeset.change(given: true, elsewhere: false, until: ~D[2026-04-30])
    |> Repo.update!()

    draft()
    old
  end

  test "accepted, what it gave under its first name cannot be dropped any more", c do
    old = whole_april()
    {:ok, _} = Billing.accept_months(c.cell.id, "2026-04-01", @actor)
    :ok = BillingDays.collect(~D[2026-07-06])
    assert %{given: true} = Repo.get_by!(Source, cell: "new", month: @april)

    # Its days under the first name are the only ones of April: they stay, also once it is removed.
    assert Directory.cells_left_over() == []
    assert Directory.drop_days(old.cell_id, @actor) == {:error, :not_found}
    draft()
    assert Enum.count(billed(), &(&1 == {@april, "Moved"})) == 1
    {:ok, _} = Directory.remove_cell("new", @actor)
    assert [%{name: "new", stay: []} = left] = Directory.cells_left_over()
    refute @april in left.months
  end

  test "dropped before it is accepted, April is billed from what the cell gives then", c do
    old = whole_april()
    assert [%{name: "a", months: [@april]}] = Directory.cells_left_over()
    {:ok, _} = Directory.drop_days(old.cell_id, @actor)
    {:ok, _} = Billing.accept_months(c.cell.id, "2026-04-01", @actor)
    :ok = BillingDays.collect(~D[2026-07-06])
    draft()
    assert Enum.count(billed(), &(&1 == {@april, "Moved"})) == 1
    assert [%{tenant_name: "Moved"} | _] = Repo.all(from d in Day, where: d.cell_id == ^c.cell.id)
  end

  test "refused, the cell is told that they are its own", c do
    before = billed()
    # Another month than the page showed.
    said = render_click(c.view, "refuse_months", %{"id" => c.cell.id, "from" => "2026-05-01"})
    assert said =~ "The months have changed"
    c.view |> element("#claim-#{c.cell.id} button", "Refuse") |> render_click()

    assert audited("billing.months_refused") == [
             %{"cell" => "new", "months" => ["2026-04-01", "2026-05-01"]}
           ]

    assert c.view |> element("#claim-#{c.cell.id}") |> has_element?() == false

    {:ok, view, _} =
      live(
        signed_in_conn(build_conn(), platform_admin_fixture()),
        "/platform/billing/statements?month=2026-04"
      )

    assert has_element?(view, "#statements-in-cells", "new")

    # Also by an older release, which goes on saying April.
    for _ <- 1..2, do: :ok = BillingDays.collect(~D[2026-07-06])
    assert [_ | _] = told = for({"a", %{"own_before" => month}} <- asked(), do: month)
    assert Enum.uniq(told) == ["2026-06-01"]
    draft()
    assert billed() == before
    assert Billing.claimed_months() == []
  end

  test "through the API", c do
    token =
      api_token_fixture(Core.scope_for(platform_admin_fixture()), ["read", "write", "admin"])

    conn = put_req_header(build_conn(), "authorization", "Bearer " <> token)
    {id, path} = {c.cell.id, "/v1/billing/claimed-months"}

    assert %{
             "data" => [%{"id" => ^id, "name" => "new", "months" => ["2026-04-01", "2026-05-01"]}]
           } =
             conn |> get(path) |> json_response(200)

    assert %{"error" => %{"code" => "changed"}} =
             conn |> post("#{path}/#{id}/refuse", %{}) |> json_response(422)

    assert conn |> post("#{path}/#{id}/accept", %{from: "2026-04-01"}) |> response(204)
    assert %{"data" => []} = conn |> get(path) |> json_response(200)
  end
end
