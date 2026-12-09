defmodule QPBX.Web.QueuesLiveTest do
  @moduledoc "The queues pages: create with agents and an overflow, edit, remove."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  alias QPBX.Core

  setup :sign_in_tenant_admin

  test "a new queue with agents, no longest wait and an overflow; changed, removed", %{
    conn: conn,
    scope: s
  } do
    {:ok, e101} = Core.create_extension(s, %{number: "101", name: "Dana"}, {:system, "test"})
    {:ok, e102} = Core.create_extension(s, %{number: "102", name: "Lior"}, {:system, "test"})
    {:ok, view, html} = live(conn, ~p"/app/queues")
    assert html =~ "No queues yet."
    view |> element("#new-queue") |> render_click()
    assert_patch(view, ~p"/app/queues/new")

    html = render_change(view, "validate", %{"queue" => %{"members_sort" => ["new"]}})
    assert html =~ "queue[members][0][extension_id]"

    params = %{
      "name" => "Support",
      "number" => "600",
      "strategy" => "fewest_calls",
      "ring_seconds" => "20",
      "max_wait_seconds" => "",
      "wrapup_seconds" => "5",
      "members_sort" => ["0", "1"],
      "members" => %{"0" => %{"extension_id" => e102.id}, "1" => %{"extension_id" => e101.id}},
      "overflow_type" => "voicemail",
      "overflow_id" => e101.id
    }

    render_change(view, "validate", %{"queue" => params})
    html = view |> form("#queue-form") |> render_submit(%{"queue" => params})
    assert html =~ "Support saved."
    assert html =~ "The agent with the fewest calls today"
    [q] = Core.list_queues(s)
    assert Enum.map(q.members, & &1.extension_id) == [e102.id, e101.id]
    assert is_nil(q.max_wait_seconds) and q.ring_seconds == 20

    # Offered as a destination elsewhere.
    {:ok, _, html} = live(conn, ~p"/app/ring-groups/new")
    assert html =~ ~s(value="queue")

    {:ok, view, _} = live(conn, ~p"/app/queues")
    assert view |> element("#delete-#{q.id}") |> render_click() =~ "Support removed."
    assert Core.list_queues(s) == []
  end

  test "an agent's status: changed on the queue's page by the admin; a change made elsewhere shows",
       %{conn: conn, scope: s} do
    {:ok, e} = Core.create_extension(s, %{number: "101", name: "Dana"}, {:system, "test"})
    q = %{name: "Support", members: [%{extension_id: e.id}]}
    {:ok, q} = Core.create_queue(s, q, {:system, "test"})
    {:ok, view, _} = live(conn, ~p"/app/queues/#{q.id}")
    assert has_element?(view, "#agent-#{e.id}", "Available")

    view |> element("#agent-form-#{e.id}") |> render_change(%{"status" => "paused:lunch"})
    assert %{status: "paused", reason: "lunch"} = Core.get_agent(s, e.id)
    assert has_element?(view, "#agent-#{e.id} span", "Paused: lunch")

    {:ok, _} = Core.toggle_agent(s, e.id, :login, {:system, "phone 101"})
    render(view)
    assert has_element?(view, "#agent-#{e.id} span", "Logged out")
  end

  test "my extension: my own status only", %{conn: conn, scope: s, admin: me} do
    {:ok, mine} = Core.create_extension(s, %{number: "101", name: "Dana"}, {:system, "test"})
    {:ok, other} = Core.create_extension(s, %{number: "102", name: "Lior"}, {:system, "test"})
    {:ok, _} = Core.set_user_extension(s, me.id, mine.id, {:system, "test"})
    {:ok, view, _} = live(conn, ~p"/app/me")
    refute has_element?(view, "#agent-#{mine.id}")

    q = %{name: "Support", members: [%{extension_id: mine.id}, %{extension_id: other.id}]}
    {:ok, _} = Core.create_queue(s, q, {:system, "test"})
    {:ok, view, _} = live(conn, ~p"/app/me")
    refute has_element?(view, "#agent-#{other.id}")

    form = element(view, "#agent-form-#{mine.id}")
    render_change(form, %{"status" => "logged_out"})
    assert %{status: "logged_out"} = Core.get_agent(s, mine.id)

    # A forged id changes nothing.
    render_change(form, %{"agent" => other.id, "status" => "logged_out"})
    assert %{status: "available"} = Core.get_agent(s, other.id)
  end

  test "the same agent twice is refused", %{conn: conn, scope: s} do
    {:ok, e101} = Core.create_extension(s, %{number: "101", name: "Dana"}, {:system, "test"})
    {:ok, view, _} = live(conn, ~p"/app/queues/new")

    html =
      view
      |> form("#queue-form")
      |> render_submit(%{
        "queue" => %{
          "name" => "Support",
          "members_sort" => ["0", "1"],
          "members" => %{"0" => %{"extension_id" => e101.id}, "1" => %{"extension_id" => e101.id}}
        }
      })

    assert html =~ "has an agent twice"
  end
end
