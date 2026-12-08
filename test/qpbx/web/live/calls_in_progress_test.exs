defmodule QPBX.Web.CallsInProgressTest do
  @moduledoc "Calls in progress among the call records: the dashboard and the call history (#30)."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Events.CallEvent

  setup :sign_in_tenant_admin

  defp event(tid, id, type),
    do: {:event, %CallEvent{type: type, tenant_id: tid, call_id: id, at: DateTime.utc_now()}}

  for path <- ["/app", "/app/calls"] do
    test "#{path}: ringing, then talk time counting, then ended until its record comes",
         %{conn: conn, tenant: t} do
      {:ok, view, _} = live(conn, unquote(path))

      ringing =
        live_call_fixture(t.id, "+97221234567", "101", %{answered: false, answered_at: nil})

      send(view.pid, event(t.id, ringing, "ringing"))
      assert has_element?(view, "#live-#{ringing}", "Ringing")
      refute has_element?(view, "#live-#{ringing}", "0:")

      end_live_call(ringing)
      talking = live_call_fixture(t.id, "+97221234568", "102")
      send(view.pid, event(t.id, talking, "answered"))
      assert has_element?(view, "#live-#{talking}", "Call in progress")
      assert has_element?(view, "#live-#{talking}", "1:05")

      # Another company's call event changes nothing.
      o = tenant_fixture()
      other = live_call_fixture(o.id, "+97229999999", "103")
      send(view.pid, event(o.id, other, "started"))
      refute has_element?(view, "#live-#{other}")

      # Ended: frozen and kept while its record is not in, then gone with no record after 30 s.
      end_live_call(talking)
      send(view.pid, event(t.id, talking, "ended"))
      assert has_element?(view, "#live-#{talking}", "Ended")
      send(view.pid, :records)
      assert has_element?(view, "#live-#{talking}", "Ended")
    end
  end

  test "an ended call with no record leaves after 30 seconds" do
    old = DateTime.add(DateTime.utc_now(), -31)
    gone = %{call_id: "a", started_at: old, ended_at: old}
    kept = %{call_id: "b", started_at: old, ended_at: DateTime.utc_now()}
    recorded = %{call_id: "c", started_at: old, ended_at: DateTime.utc_now()}
    live = %{call_id: "d", started_at: DateTime.utc_now()}

    assert [^live, ^kept] =
             QPBX.Web.LiveCallsParts.still_live([live], [gone, kept, recorded], ["c"])

    assert_receive :records, 4_000
  end
end
