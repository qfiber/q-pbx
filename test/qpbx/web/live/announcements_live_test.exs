defmodule QPBX.Web.AnnouncementsLiveTest do
  @moduledoc "The announcement pages: a recording, where the call goes after it, the list, remove."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  alias QPBX.{Core, Telephony}
  alias QPBX.Migration.FreePBXSample

  setup :sign_in_tenant_admin

  test "made with a recording and a menu after it; listed; removed", %{conn: conn, scope: s} do
    {:ok, _view, html} = live(conn, ~p"/app/announcements/new")
    # No recording yet: the page says where to upload one.
    assert html =~ "No prompts yet."

    {:ok, p} = Telephony.upload_prompt(s, "We moved", FreePBXSample.wav(), {:system, "test"})
    {:ok, menu} = Core.create_ivr(s, %{name: "Main"}, {:system, "test"})

    {:ok, view, _html} = live(conn, ~p"/app/announcements/new")
    params = %{"name" => "Moved", "prompt_id" => p.id, "skippable" => "true"}

    html =
      render_change(view, "validate", %{"announcement" => Map.put(params, "next_type", "ivr")})

    assert html =~ "announcement[next_id]"

    params = Map.merge(params, %{"next_type" => "ivr", "next_id" => menu.id})
    html = view |> form("#announcement-form") |> render_submit(%{"announcement" => params})
    assert html =~ "Moved saved."
    assert html =~ "We moved" and html =~ "An IVR menu"

    [a] = Core.list_announcements(s)
    assert %{prompt_id: pid, skippable: true, next_type: "ivr"} = a
    assert pid == p.id

    {:ok, view, html} = live(conn, ~p"/app/announcements")
    assert html =~ "Moved"
    assert view |> element("#delete-#{a.id}") |> render_click() =~ "Moved removed."
    assert [] = Core.list_announcements(s)
  end

  test "the destination picker offers announcements", %{conn: conn, scope: s} do
    {:ok, _} =
      Core.create_announcement(
        s,
        %{name: "Closed", prompt_id: Ecto.UUID.generate()},
        {:system, "t"}
      )

    {:ok, view, _html} = live(conn, ~p"/app/announcements/new")

    html =
      render_change(view, "validate", %{
        "announcement" => %{"name" => "x", "next_type" => "announcement"}
      })

    assert html =~ "Closed"
  end
end
