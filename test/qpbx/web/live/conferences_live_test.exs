defmodule QPBX.Web.ConferencesLiveTest do
  @moduledoc "The conference rooms pages: create with PINs, edit without retyping them, remove."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  alias QPBX.Core

  setup :sign_in_tenant_admin

  test "a new room with PINs; edited without retyping them; removed", %{conn: conn, scope: s} do
    {:ok, view, html} = live(conn, ~p"/app/conferences")
    assert html =~ "No conference rooms yet."
    view |> element("#new-conference") |> render_click()
    assert_patch(view, ~p"/app/conferences/new")

    html =
      view
      |> form("#conference-form", conference: %{name: "Board", wait_for_moderator: "true"})
      |> render_submit()

    assert html =~ "needs a moderator PIN"

    view
    |> form("#conference-form",
      conference: %{
        name: "Board",
        number: "700",
        pin: "4826",
        moderator_pin: "9371",
        wait_for_moderator: "true"
      }
    )
    |> render_submit()

    assert_patch(view, ~p"/app/conferences")
    [room] = Core.list_conferences(s)
    assert room.pin_hash && room.moderator_pin_hash && room.wait_for_moderator
    assert render(view) =~ "When a moderator joins"

    {:ok, view, html} = live(conn, ~p"/app/conferences/#{room.id}")
    assert html =~ "saved; type to replace"
    refute html =~ room.pin_hash

    view |> form("#conference-form", conference: %{name: "Board room"}) |> render_submit()
    [room] = Core.list_conferences(s)
    assert room.name == "Board room" and room.pin_hash

    {:ok, view, _} = live(conn, ~p"/app/conferences")
    view |> element("#delete-#{room.id}") |> render_click()
    assert Core.list_conferences(s) == []
  end

  test "a saved room shows who is in it now, and follows the room's events", %{
    conn: conn,
    scope: s,
    admin: admin
  } do
    {:ok, room} = Core.create_conference(s, %{name: "Board"}, admin)
    {:ok, view, html} = live(conn, ~p"/app/conferences/#{room.id}")
    assert html =~ "Nobody is in the room."

    # An event of this room asks the list again (still nobody: no FreeSWITCH here).
    QPBX.Events.publish(%QPBX.Events.ConferenceEvent{
      type: "joined",
      tenant_id: s.tenant_id,
      conference_id: room.id,
      at: DateTime.utc_now()
    })

    assert render(view) =~ "Nobody is in the room."
    {:ok, _view, html} = live(conn, ~p"/app/conferences/new")
    refute html =~ "In the room now"
  end
end
