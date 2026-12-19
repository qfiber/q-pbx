defmodule QPBX.Web.ReachLiveTest do
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Reach}

  setup :sign_in_tenant_admin

  defp in_plan(tenant) do
    plan = Core.get_plan!(tenant.plan_id)
    {:ok, _} = Core.update_plan(plan, %{features: %{"reach" => true}}, {:system, "test"})
  end

  test "the rules: saved, checked, off without the plan's feature", %{
    conn: conn,
    tenant: tenant,
    scope: scope
  } do
    {:ok, view, _} = live(conn, ~p"/app/reach/settings")
    assert has_element?(view, "#reach-not-in-plan")
    in_plan(tenant)
    {:ok, view, _} = live(conn, ~p"/app/reach/settings")
    refute has_element?(view, "#reach-not-in-plan")

    form = form(view, "#reach-form", reach: %{time_zone: "Mars"})
    assert render_submit(form) =~ "is not a time zone"

    view
    |> form("#reach-form",
      reach: %{
        time_zone: "Europe/Paris",
        outside_hours: "refuse",
        calls_per_number: "",
        retries: "2",
        retry_outcomes: ["busy"],
        rules: %{"0" => %{days: ["1", "2"], from: "10:00", to: "12:00"}}
      }
    )
    |> render_submit()

    assert %{
             time_zone: "Europe/Paris",
             outside_hours: "refuse",
             calls_per_number: nil,
             retries: 2,
             retry_outcomes: ["busy"],
             rules: [%{days: [1, 2], from: "10:00", to: "12:00"}]
           } = Reach.settings(scope)

    # The only hours ticked away.
    view
    |> form("#reach-form")
    |> render_submit(%{reach: %{rules_drop: ["", "0"]}})

    assert Reach.settings(scope).rules == []
  end

  test "numbers not to call again: added as dialled, and removed", %{conn: conn, scope: scope} do
    {:ok, view, _} = live(conn, ~p"/app/reach/opt-outs")
    add = &(view |> form("#opt-out-form", opt_out: %{number: &1}) |> render_submit())
    assert add.("abc") =~ "is not a number that can be called"
    add.("052-123-4567")
    assert [%{id: id, number: "+972521234567"}] = Reach.list_opt_outs(scope)
    assert has_element?(view, "#opt-outs", "+972521234567")
    view |> element("#delete-#{id}") |> render_click()
    assert Reach.list_opt_outs(scope) == []
  end

  describe "the calls" do
    setup %{tenant: tenant, scope: scope} do
      in_plan(tenant)
      {:ok, ivr} = Core.create_ivr(scope, %{name: "Orders"}, {:system, "test"})
      {:ok, _} = Reach.put_settings(scope, %{rules: []}, {:system, "test"})
      %{ivr: ivr}
    end

    defp ask(scope, ivr, number, ref) do
      attrs = %{number: number, ivr_id: ivr.id, external_id: ref}
      {:ok, call} = Reach.submit(scope, attrs, {:system, "test"})
      call
    end

    # The page reads the calls again in a moment, once for many changes.
    defp reloaded(view) do
      send(view.pid, :reload)
      render(view)
    end

    test "appear and change as they go, another company's never; searched; a waiting one cancelled",
         %{conn: conn, scope: scope, ivr: ivr} do
      {:ok, view, _} = live(conn, ~p"/app/reach")
      assert has_element?(view, "#no-reach-calls")

      call = ask(scope, ivr, "0521234567", "order 7")
      assert :sys.get_state(view.pid).socket.assigns.reloading
      reloaded(view)
      row = "#reach-#{call.id}"
      assert has_element?(view, row, "order 7") and has_element?(view, row, "Waiting")

      {:ok, page, _} = live(conn, ~p"/app/reach/calls/#{call.id}")
      now = DateTime.utc_now()
      [_] = Reach.take(Core.my_tenant(scope), %{}, 5, now)
      {:ok, _} = Reach.step(call.id, :placed)
      assert reloaded(view) =~ "Ringing"
      {:ok, _} = Reach.step(call.id, :answered, %{call_id: Ecto.UUID.generate()})
      key = %{ivr_id: ivr.id, menu: "Orders", key: "3", valid: false}
      {:ok, _} = Reach.step(call.id, :key, key)
      {:ok, done} = Reach.step(call.id, :ended, %{outcome: :answered, reason: "NORMAL_CLEARING"})
      reloaded(view)
      assert has_element?(view, row, "Answered") and has_element?(view, "#reach-today", "1")
      assert has_element?(page, "#reach-tries", "Answered")
      assert has_element?(page, "#reach-keys", "Not in the menu")
      assert has_element?(page, "#call-record[href='/app/calls/#{done.call_id}']")

      other =
        Core.scope_for(user_fixture(tenant_fixture(%{plan_id: Core.my_tenant(scope).plan_id})))

      {:ok, menu} = Core.create_ivr(other, %{name: "Theirs"}, {:system, "test"})
      theirs = ask(other, menu, "0529999999", "theirs")
      refute reloaded(view) =~ "theirs"
      assert {:error, {:live_redirect, _}} = live(conn, ~p"/app/reach/calls/#{theirs.id}")
      render_click(view, "cancel_call", %{"id" => theirs.id})
      assert %{status: "waiting"} = Reach.get(other, theirs.id)

      second = ask(scope, ivr, "0527654321", "order 8")
      filter = &(view |> form("#reach-filter", f: &1) |> render_change())
      filter.(%{number: "052-765"})
      refute has_element?(view, row)
      view |> element("#cancel-#{second.id}") |> render_click()
      assert has_element?(view, "#reach-#{second.id}", "Cancelled")
      assert %{outcome: "cancelled", due_at: nil} = Reach.get(scope, second.id)
      assert {:error, :not_waiting} = Reach.cancel(scope, second.id, {:system, "test"})
      filter.(%{number: "", outcome: "answered"})
      assert has_element?(view, row) and not has_element?(view, "#reach-#{second.id}")
    end

    test "a test call: to an extension or the test number, whatever the hours", %{
      conn: conn,
      scope: scope,
      ivr: ivr
    } do
      {:ok, _} = Core.create_extension(scope, %{number: "101", name: "Desk"}, {:system, "test"})

      weeks = %{
        name: "Closed",
        starts_on: Date.utc_today() |> Date.add(-2),
        ends_on: Date.utc_today() |> Date.add(9)
      }

      {:ok, _} = Core.create_holiday(scope, weeks, {:system, "test"})

      assert {:error, _} =
               Reach.submit(scope, %{number: "101", ivr_id: ivr.id}, {:system, "test"})

      {:ok, view, _} = live(conn, ~p"/app/reach")

      try_it = fn number ->
        unless has_element?(view, "#test-form"),
          do: view |> element("#test-call") |> render_click()

        view |> form("#test-form", test: %{number: number, ivr_id: ivr.id}) |> render_submit()
      end

      assert try_it.("abc") =~ "is not a number that can be called"
      assert try_it.("101") =~ "Calling 101."
      assert try_it.("0521234567") =~ "is not an extension or the test number"
      {:ok, rules, _} = live(conn, ~p"/app/reach/settings")
      rules |> form("#reach-form", reach: %{test_number: "0521234567"}) |> render_submit()
      assert try_it.("0521234567") =~ "Calling +972521234567."

      assert [%{number: "+972521234567"}, %{number: "101"}] =
               calls = Reach.list(scope, %{}, "Etc/UTC")

      now = DateTime.utc_now()
      assert Enum.all?(calls, &(&1.test and not DateTime.after?(&1.due_at, now)))
    end
  end
end
