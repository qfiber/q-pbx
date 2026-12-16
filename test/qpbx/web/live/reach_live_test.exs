defmodule QPBX.Web.ReachLiveTest do
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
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
end
