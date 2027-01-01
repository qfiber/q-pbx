defmodule QPBX.Web.CellsMovesTest do
  @moduledoc "The directory's pages of companies that move between cells, and how such a company looks in a cell (#10, M-5)."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  import QPBX.MadeUpCells, only: [cell: 2]
  alias QPBX.{Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Directory.Entry

  @moduletag :capture_log
  @actor {:system, "t"}

  describe "on the directory" do
    setup %{conn: conn} do
      DirectoryNginx.setup_directory()
      [a, b] = for name <- ~w(a b), do: cell(name, "https://#{name}.cells.test")
      id = Ecto.UUID.generate()

      Repo.insert!(%Entry{
        kind: "slug",
        value: "dental",
        cell_id: a.id,
        organization_id: id,
        ticket: 1
      })

      {conn, _} = signed_in(conn, platform_admin_fixture())
      %{conn: conn, a: a, b: b, id: id}
    end

    defp says(cell, id, said),
      do: {:ok, _} = Directory.moves_of(cell, [Map.put(said, "id", id)])

    defp again(view) do
      send(view.pid, :again)
      render(view)
    end

    defp started(c) do
      {:ok, move} = Directory.start_move(c.id, "b", @actor)
      {:ok, view, _} = live(c.conn, ~p"/platform/cells/moves/#{move.id}")
      {move, view}
    end

    defp prepared(c, move, more \\ %{}) do
      theirs = Ecto.UUID.generate()
      ours = Ecto.UUID.generate()

      says(c.a, move.id, %{
        "trunks" => [%{"id" => theirs, "name" => "Old carrier"}],
        "phones" => ["101-desk"],
        "carriers" => ["Own PBX line"]
      })

      said = %{
        "prepared_at" => "now",
        "rows_total" => 10,
        "rows_done" => 10,
        "trunks" => [%{"id" => ours, "name" => "New carrier"}],
        "stands" => [],
        "dns" => [%{"name" => "dental.pbx.test", "here" => false, "addresses" => ["192.0.2.1"]}]
      }

      says(c.b, move.id, Map.merge(said, more))
      {theirs, ours}
    end

    test "a move is started from the company's row, to one of the other cells", c do
      assert {:error, {:live_redirect, %{to: "/platform/cells/companies"}}} =
               live(c.conn, ~p"/platform/cells/moves/new/#{Ecto.UUID.generate()}")

      {:ok, view, html} = live(c.conn, ~p"/platform/cells/moves/new/#{c.id}")
      assert html =~ "Move dental"
      assert has_element?(view, "#move_cell option", "b")
      refute has_element?(view, "#move_cell option", "a")

      {:error, {:live_redirect, %{to: to}}} =
        view |> form("#start-move", move: %{cell: "b"}) |> render_submit()

      assert [%{state: "preparing"} = move] = Directory.list_moves()
      assert to == "/platform/cells/moves/#{move.id}"

      # Not twice.
      {:ok, view, _} = live(c.conn, ~p"/platform/cells/moves/new/#{c.id}")

      assert view |> form("#start-move", move: %{cell: "b"}) |> render_submit() =~
               "It moves already"

      {:ok, list, _} = live(c.conn, ~p"/platform/cells/moves")
      assert has_element?(list, "#move-#{move.id}", "dental")
      assert has_element?(list, "#move-#{move.id}", "Copying")
    end

    test "how far it is, what stands in the way and what to do outside", c do
      {move, view} = started(c)
      assert has_element?(view, "#copy", "within a minute")
      assert has_element?(view, "#in-the-way", "not copied yet")
      assert has_element?(view, "#switch-form button[disabled]")

      prepared(c, move, %{
        "stands" => ["plan", "certificate"],
        "certificate" => "waiting: <b>x</b>",
        "error" => "no answer"
      })

      html = again(view)
      assert html =~ "Records: 10 of 10"
      assert has_element?(view, "#in-the-way", "Its plan is not in the new cell")
      assert html =~ "waiting: &lt;b&gt;x&lt;/b&gt;"
      assert has_element?(view, "#copy-error", "no answer")
      # Still to the old cell.
      assert has_element?(view, "#dns-records", "a.cells.test")
      assert has_element?(view, "#dns-records", "192.0.2.1")
      assert has_element?(view, "#phones-by-hand", "101-desk")
      assert has_element?(view, "#carriers", "Own PBX line")

      view |> element("#cancel-move") |> render_click()
      assert [%{state: "cancelled"}] = Directory.list_moves()
      refute has_element?(view, "#switch-form")
    end

    test "the switch: a trunk for each, now or at the platform's time, tried again after a failure",
         c do
      {:ok, _} = Core.update_platform_settings(%{default_timezone: "Asia/Jerusalem"}, @actor)
      {move, view} = started(c)
      {theirs, ours} = prepared(c, move)
      again(view)

      html = view |> form("#switch-form") |> render_submit()
      assert html =~ "Choose the new cell&#39;s trunk for: Old carrier"

      form =
        &form(view, "#switch-form",
          switch: Map.merge(%{trunks: %{theirs => ours}, wait_minutes: 5}, &1)
        )

      assert form.(%{pause_minutes: 500}) |> render_submit() =~ "must be less than or equal to"

      # What was typed stays when the page is read again.
      form.(%{pause_minutes: 7}) |> render_change()
      again(view)
      assert has_element?(view, "#switch_pause_minutes[value='7']")
      assert has_element?(view, "#trunk-#{theirs} option[selected]", "New carrier")

      form.(%{begin_at: "2099-07-01T03:00", pause_minutes: 7}) |> render_submit()

      assert [%{state: "preparing", begin_at: ~U[2099-07-01 00:00:00Z], pause_minutes: 7}] =
               Directory.list_moves()

      assert has_element?(view, "#planned")

      form.(%{begin_at: "", pause_minutes: 7}) |> render_submit()
      assert [%{state: "moving", try: 1, wait_minutes: 5}] = Directory.list_moves()
      assert has_element?(view, "#switching", "brought up to date")

      says(c.b, move.id, %{"ready" => 1})
      again(view)
      assert has_element?(view, "#switching", "waits for its calls")
      says(c.a, move.id, %{"ready" => 1})
      again(view)
      assert has_element?(view, "#switching", "It is paused since")

      :ok = Directory.give_up_move(c.b, move.id, 1, "disk full")
      again(view)
      assert has_element?(view, "#problem", "disk full")
      assert has_element?(view, "#switch-form")
    end

    test "after it: the records to change, the phones, late calls, and the old copy", c do
      {move, view} = started(c)
      {theirs, ours} = prepared(c, move)
      {:ok, _} = Directory.switch_move(move.id, %{trunks: %{theirs => ours}}, @actor)
      says(c.b, move.id, %{"ready" => 1})
      says(c.a, move.id, %{"ready" => 1})
      :ok = Directory.move_over(c.b, move.id, 1)
      again(view)
      assert has_element?(view, "#old-copy", "taking it over")
      refute has_element?(view, "#remove-copy")
      assert view |> render_click("cancel") =~ "Too late"

      says(c.b, move.id, %{
        "arrived" => true,
        "phones" => %{"online" => 1, "away" => ["102-desk"]},
        "dns" => [%{"name" => "dental.pbx.test", "here" => true, "addresses" => ["192.0.2.2"]}]
      })

      says(c.a, move.id, %{"calls" => 2, "last_call" => "2027-01-01 08:04:19"})
      again(view)
      assert has_element?(view, "#dns-records", "b.cells.test")
      assert has_element?(view, "#phones", "1 phone is online")
      assert has_element?(view, "#phones-away", "102-desk")
      assert has_element?(view, "#late-calls", "2 calls still came")
      assert has_element?(view, "#old-copy", "A locked copy stays")

      view |> element("#remove-copy") |> render_click()
      assert [%{remove_asked: true}] = Directory.list_moves()
      assert has_element?(view, "#old-copy", "no call came there for 30 minutes")

      says(c.a, move.id, %{"removed" => true})
      again(view)
      assert has_element?(view, "#old-copy", "Its copy was removed on")
    end
  end

  test "no such page without cells", %{conn: conn} do
    {conn, _} = signed_in(conn, platform_admin_fixture())
    assert conn |> get(~p"/platform/cells/moves") |> response(404)
  end

  describe "in the old cell" do
    setup %{conn: conn} do
      plan = plan_fixture()
      {reseller, _} = reseller_admin_fixture(%{plan_ids: [plan.id]})
      tenant = tenant_fixture(%{name: "Dental", reseller_id: reseller.id, plan_id: plan.id})
      {conn, _} = signed_in(conn, platform_admin_fixture())
      %{conn: conn, tenant: tenant, reseller: reseller}
    end

    test "it is moving, not suspended, and nobody changes it", c do
      :ok = Core.hold_tenant(c.tenant.id)
      {:ok, view, html} = live(c.conn, ~p"/platform/tenants/#{c.tenant.id}")
      assert html =~ "Moving to another cell"
      refute has_element?(view, "#tenant-suspended")
      assert has_element?(view, "#tenant-moving", "a few minutes at most")

      for event <- ~w(suspend resume save delete add_admin),
          do: assert(render_click(view, event, %{}) =~ "Not saved: this organization is moving")

      {:ok, list, _} = live(c.conn, ~p"/platform/tenants")
      assert has_element?(list, "#tenants", "Moving to another cell")

      :ok = Core.tenant_gone(c.tenant.id, "b", "https://b.test")
      {:ok, _, html} = live(c.conn, ~p"/platform/tenants/#{c.tenant.id}")
      assert html =~ "Now in the cell b"
    end

    test "a page opened before the pause refuses changes too", c do
      {:ok, view, _} = live(c.conn, ~p"/platform/tenants/#{c.tenant.id}")
      :ok = Core.hold_tenant(c.tenant.id)
      assert render_click(view, "suspend", %{}) =~ "Not saved"
      assert has_element?(view, "#tenant-moving")
      assert Core.get_tenant!(c.tenant.id).suspended_at == nil
    end

    test "its people and keys are told to try again, not that it is suspended", c do
      user = user_fixture(c.tenant, "tenant_admin")
      token = user |> Core.scope_for() |> api_token_fixture(["read"])
      :ok = Core.hold_tenant(c.tenant.id)
      assert {:error, :moving} = Core.authenticate_api_key(token)

      assert %{"error" => %{"code" => "moving"}} =
               build_conn()
               |> put_req_header("authorization", "Bearer " <> token)
               |> get(~p"/v1/extensions")
               |> json_response(409)

      {:ok, _} = Core.suspend(c.reseller, @actor)
      assert {:error, :suspended} = Core.authenticate_api_key(token)
    end

    test "the copy that stays counts for nobody", c do
      {:ok, _} =
        Core.create_extension(
          %Core.Scope{kind: :tenant, tenant_id: c.tenant.id},
          %{number: "101", name: "A"},
          @actor
        )

      rid = c.reseller.id
      assert %{^rid => %{tenants: 1, extensions: 1}} = Core.reseller_use_here([rid])
      :ok = Core.hold_tenant(c.tenant.id)
      assert %{^rid => %{tenants: 1}} = Core.reseller_use_here([rid])
      :ok = Core.tenant_gone(c.tenant.id, "b", "https://b.test")
      assert %{^rid => %{tenants: 0, extensions: 0, numbers: 0}} = Core.reseller_use_here([rid])
      refute Map.has_key?(Core.count_by_tenant(), c.tenant.id)
    end

    test "out of the directory, only the platform's admin deletes the copy", c do
      :ok = Core.hold_tenant(c.tenant.id)
      delete = &render_submit(&1, "delete", %{"delete" => %{"confirm" => c.tenant.slug}})

      # Paused only: no directory says so here, but it is this cell's still.
      {:ok, view, _} = live(c.conn, ~p"/platform/tenants/#{c.tenant.id}")
      assert delete.(view) =~ "Not saved"

      :ok = Core.tenant_gone(c.tenant.id, "b", "https://b.test")
      DirectoryNginx.setup_directory()
      DirectoryNginx.join()
      {:ok, view, html} = live(c.conn, ~p"/platform/tenants/#{c.tenant.id}")
      refute html =~ "no longer in the directory"
      assert delete.(view) =~ "Not saved"

      {:ok, _} = Directory.leave(@actor)
      {:ok, view, html} = live(c.conn, ~p"/platform/tenants/#{c.tenant.id}")
      assert html =~ "no longer in the directory"
      assert render_click(view, "suspend", %{}) =~ "Not saved"
      delete.(view)
      assert_redirect(view, "/platform/tenants")
      assert Core.get_tenant(c.tenant.id) == nil
      assert Enum.any?(Core.list_audit_logs(limit: 20), &(&1.action == "move.removed"))
    end
  end
end
