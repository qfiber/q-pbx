defmodule QPBX.Web.AgentChangesLiveTest do
  @moduledoc "Agent changes page (#66): a waiting change appears, approved or rejected; the switch."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  setup :sign_in_tenant_admin

  defp propose(scope, pattern) do
    {key, _} = api_key_fixture(scope, ["read", "write"], %{name: "agent"})

    {:ok, c} =
      Core.propose_agent_change(scope, key, %{
        tool: "create_dial_rule",
        method: "post",
        path: "/v1/dial-rules",
        body: %{"pattern" => pattern, "action" => "block"},
        summary: "create_dial_rule: POST /v1/dial-rules #{pattern}"
      })

    c
  end

  test "an admin sees a waiting change appear, approves one and rejects another", %{
    conn: conn,
    scope: scope
  } do
    {:ok, view, html} = live(conn, ~p"/app/agent-changes")
    assert html =~ "No changes from agents yet."

    a = propose(scope, "+.")
    b = propose(scope, "+1.")
    html = render(view)
    assert html =~ "create_dial_rule: POST /v1/dial-rules +." and html =~ "Waiting"

    assert view |> element("#approve-#{a.id}") |> render_click() =~ "Approved and applied."
    assert [%{pattern: "+."}] = Core.list_dial_rules(scope)

    assert view |> element("#reject-#{b.id}") |> render_click() =~ "Rejected."
    refute has_element?(view, "#approve-#{b.id}")
    assert length(Core.list_dial_rules(scope)) == 1
  end

  test "the switch makes every agent change wait", %{conn: conn, scope: scope} do
    {:ok, view, _} = live(conn, ~p"/app/agent-changes")
    refute Core.agent_changes_approval?(scope)
    view |> form("#always-form", %{always: "true"}) |> render_change()
    assert Core.agent_changes_approval?(scope)
    view |> form("#always-form", %{always: "false"}) |> render_change()
    refute Core.agent_changes_approval?(scope)
  end
end
