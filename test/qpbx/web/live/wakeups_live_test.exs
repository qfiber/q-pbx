defmodule QPBX.Web.WakeupsLiveTest do
  @moduledoc "Wake-up calls page (#52): set, changed by an event elsewhere, cancelled."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest

  setup :sign_in_tenant_admin

  test "the front desk sets a wake-up, sees one set elsewhere, and cancels it", %{
    conn: conn,
    scope: scope
  } do
    {:ok, e101} =
      QPBX.Core.create_extension(scope, %{number: "101", name: "Room A"}, {:system, "t"})

    {:ok, e102} =
      QPBX.Core.create_extension(scope, %{number: "102", name: "Room B"}, {:system, "t"})

    {:ok, view, html} = live(conn, ~p"/app/wakeups")
    assert html =~ "No wake-up calls." and html =~ "*68"

    html =
      view
      |> form("#wakeup-form", wakeup: %{extension_id: e101.id, at: "06:45", daily: "true"})
      |> render_submit()

    assert html =~ "Wake-up call set." and html =~ "06:45" and html =~ "Every day"

    # Set from the phone or the API: the page follows its event.
    {:ok, w} = QPBX.Telephony.set_wakeup(scope, e102.id, %{"at" => "08:10"}, {:system, "t"})
    assert render(view) =~ "08:10"

    assert view |> element("#cancel-#{w.id}") |> render_click() =~ "Wake-up call cancelled."
    refute render(view) =~ "08:10"

    assert view
           |> form("#wakeup-form", wakeup: %{extension_id: "", at: "07:00"})
           |> render_submit() =~ "Choose an extension."
  end
end
