defmodule QPBX.Web.QueuesLiveTest do
  @moduledoc "The queues pages: create with agents and an overflow, edit, remove."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  alias QPBX.Core
  alias QPBX.Telephony.Callbacks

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
      "announce_seconds" => "60",
      "wrapup_seconds" => "5",
      "members_sort" => ["0", "1"],
      "members" => %{"0" => %{"extension_id" => e102.id}, "1" => %{"extension_id" => e101.id}},
      "overflow_type" => "voicemail",
      "overflow_id" => e101.id,
      "hold_prompt_id" => ""
    }

    render_change(view, "validate", %{"queue" => params})
    html = view |> form("#queue-form") |> render_submit(%{"queue" => params})
    assert html =~ "Support saved."
    assert html =~ "The agent with the fewest calls today"
    [q] = Core.list_queues(s)
    assert Enum.map(q.members, & &1.extension_id) == [e102.id, e101.id]
    assert is_nil(q.max_wait_seconds) and q.ring_seconds == 20
    assert q.announce_seconds == 60

    # Offered as a destination elsewhere.
    {:ok, _, html} = live(conn, ~p"/app/ring-groups/new")
    assert html =~ ~s(value="queue")

    {:ok, view, _} = live(conn, ~p"/app/queues")
    assert view |> element("#delete-#{q.id}") |> render_click() =~ "Support removed."
    assert Core.list_queues(s) == []
  end

  test "callbacks: switched on, their settings, who waits for one on the live page", %{
    conn: conn,
    scope: s
  } do
    start_supervised!(QPBX.Telephony.Queues)
    {:ok, view, _} = live(conn, ~p"/app/queues/new")
    refute has_element?(view, "#callback-settings")
    on = %{"name" => "Support", "callback_enabled" => "true"}
    render_change(view, "validate", %{"queue" => on})
    assert has_element?(view, "#callback-settings")
    params = Map.merge(on, %{"callback_key" => "7", "callback_tries" => "20"})

    assert view |> form("#queue-form", %{"queue" => params}) |> render_submit() =~
             "must be less than or equal to 10"

    params = %{params | "callback_tries" => "2"}
    view |> form("#queue-form", %{"queue" => params}) |> render_submit()

    assert [%{callback_enabled: true, callback_key: "7", callback_tries: 2} = q] =
             Core.list_queues(s)

    {:ok, view, _} = live(conn, ~p"/app/queues/#{q.id}/live")
    assert has_element?(view, "#no-callbacks")

    wait = %{
      tenant_id: s.tenant_id,
      queue_id: q.id,
      call_uuid: Ecto.UUID.generate(),
      joined_at: DateTime.utc_now()
    }

    {:ok, c} = Callbacks.request(q, wait, "+972541112233", nil)
    # Asked for again: the first one keeps its place, and is the only one.
    again = %{wait | call_uuid: Ecto.UUID.generate()}
    {:ok, _} = Callbacks.request(q, again, "+972541112233", nil)
    Callbacks.dialling(c.id)
    send(view.pid, :tick)
    assert view |> element("#callback-#{c.id}") |> render() =~ "+972541112233"
    assert view |> element("#callbacks") |> render() =~ "Not answered 1 of 2 times"
    assert [_] = Callbacks.list(s.tenant_id, q.id)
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
