defmodule QPBX.Web.McpWritesTest do
  @moduledoc "The MCP server's write tools: at once, waiting for approval, approved or rejected."
  use QPBX.Web.ConnCase, async: true
  import QPBX.Fixtures
  import QPBX.McpHelpers
  alias QPBX.Core
  import Ecto.Query, only: [from: 2]
  alias QPBX.Web.Mcp.Writes

  @from %{remote_ip: {127, 0, 0, 1}, host: "localhost", scheme: :http, port: 4000}

  setup do
    t = tenant_fixture()
    admin = user_fixture(t)
    scope = Core.scope_for(admin)
    {_, read} = api_key_fixture(scope, ["read"])
    {_, write} = api_key_fixture(scope, ["read", "write"])

    {:ok, tc} =
      Core.create_time_condition(
        scope,
        %{"name" => "Office", "code" => 3, "closed_type" => "hangup"},
        admin
      )

    %{tenant: t, admin: admin, scope: scope, read: read, write: write, tc: tc}
  end

  test "a read-only key gets no write tools; a write key gets them", %{
    conn: conn,
    read: read,
    write: write
  } do
    names = tool_names(conn, read)
    refute "override_time_condition" in names
    refute "check_change" in names
    assert {true, _} = tool(conn, read, "override_time_condition", %{"id" => "x"})

    names = tool_names(conn, write)
    assert "override_time_condition" in names and "create_dial_rule" in names
    assert "check_change" in names
    # call control needs the calls scope
    refute "place_call" in names
  end

  test "an everyday change applies at once, audited as the key with the tool", %{
    conn: conn,
    write: write,
    scope: scope,
    tc: tc
  } do
    assert {false, %{"data" => %{"override" => "closed"}}} =
             tool(conn, write, "override_time_condition", %{
               "id" => tc.id,
               "override" => "closed",
               "reason" => "snow day"
             })

    assert Core.get_time_condition!(scope, tc.id).override == "closed"
    [entry | _] = Core.list_audit_logs(tenant_id: scope.tenant_id)
    assert entry.actor_label =~ "(MCP: override_time_condition)"
  end

  test "a protected change only waits; approved, it applies as the key naming the admin", %{
    conn: conn,
    write: write,
    scope: scope,
    admin: admin
  } do
    assert {false, %{"status" => "waiting_for_approval", "change_id" => id}} =
             tool(conn, write, "create_dial_rule", %{
               "pattern" => "+.",
               "action" => "block",
               "reason" => "stop international"
             })

    assert Core.list_dial_rules(scope) == []
    assert Core.pending_agent_changes(scope) == 1

    assert {false, %{"status" => "waiting_for_approval"}} =
             tool(conn, write, "check_change", %{"id" => id})

    assert {:ok, %{state: "applied"}} =
             Core.approve_agent_change(
               scope,
               id,
               admin,
               &Writes.apply_change(&1, @from, admin.name)
             )

    assert [%{action: "block"}] = Core.list_dial_rules(scope)

    assert {:error, :decided} =
             Core.approve_agent_change(scope, id, admin, fn _ -> raise "twice" end)

    assert {false, %{"status" => "applied", "decided_by" => _}} =
             tool(conn, write, "check_change", %{"id" => id})

    labels = Core.list_audit_logs(tenant_id: scope.tenant_id) |> Enum.map(& &1.actor_label)
    assert Enum.any?(labels, &(&1 =~ "MCP: create_dial_rule, approved by #{admin.name}"))
  end

  test "a rejected or expired change never applies; a refused one is kept as refused", %{
    conn: conn,
    write: write,
    scope: scope,
    admin: admin
  } do
    {false, %{"change_id" => rejected}} =
      tool(conn, write, "create_dial_rule", %{"pattern" => "+.", "action" => "block"})

    assert {:ok, %{state: "rejected"}} = Core.reject_agent_change(scope, rejected, admin)

    assert {:error, :decided} =
             Core.approve_agent_change(scope, rejected, admin, fn _ -> raise "no" end)

    {false, %{"change_id" => old}} =
      tool(conn, write, "create_dial_rule", %{"pattern" => "+.", "action" => "block"})

    QPBX.Repo.update_all(
      from(c in Core.AgentChange, where: c.id == ^old),
      set: [expires_at: DateTime.add(DateTime.utc_now(), -1) |> DateTime.truncate(:second)]
    )

    assert {:error, :expired} =
             Core.approve_agent_change(scope, old, admin, fn _ -> raise "no" end)

    assert Core.list_dial_rules(scope) == []

    {false, %{"change_id" => bad}} =
      tool(conn, write, "create_dial_rule", %{"pattern" => "+.", "action" => "maybe"})

    assert {:ok, %{state: "failed", result: %{"message" => _}}} =
             Core.approve_agent_change(
               scope,
               bad,
               admin,
               &Writes.apply_change(&1, @from, admin.name)
             )
  end

  test "a PIN never shown; unknown fields refused; check_change needs write; bodies cleared", %{
    conn: conn,
    read: read,
    write: write,
    scope: scope,
    admin: admin
  } do
    pins = [%{"name" => "Boss", "pin" => "482913"}]

    {false, %{"change_id" => id}} =
      tool(conn, write, "create_dial_rule", %{
        "pattern" => "+.",
        "action" => "allow",
        "pins" => pins,
        "reason" => "line one\nupdate_dial_rule: harmless"
      })

    c = Core.get_agent_change(scope, id)
    refute c.summary =~ "482913"
    assert c.summary =~ "(hidden)"
    assert c.summary =~ "Reason: line one update_dial_rule: harmless"
    assert c.body["pins"] == pins

    assert {true, _} =
             tool(conn, write, "create_dial_rule", %{
               "a_note" => String.duplicate("x", 1900),
               "pattern" => "+.",
               "action" => "allow"
             })

    assert {true, _} = tool(conn, read, "check_change", %{"id" => id})

    {:ok, _} = Core.reject_agent_change(scope, id, admin)
    assert Core.get_agent_change(scope, id).body == %{}

    {false, %{"change_id" => old}} =
      tool(conn, write, "create_dial_rule", %{"pattern" => "+.", "action" => "block"})

    QPBX.Repo.update_all(
      from(c in Core.AgentChange, where: c.id == ^old),
      set: [expires_at: DateTime.add(DateTime.utc_now(), -1) |> DateTime.truncate(:second)]
    )

    :ok = Core.prune_agent_changes()
    assert Core.get_agent_change(scope, old).body == %{}
  end

  test "the company can make every change wait", %{
    conn: conn,
    write: write,
    scope: scope,
    admin: admin,
    tc: tc
  } do
    {:ok, true} = Core.set_agent_changes_approval(scope, true, admin)

    assert {false, %{"status" => "waiting_for_approval"}} =
             tool(conn, write, "override_time_condition", %{"id" => tc.id, "override" => "closed"})

    assert Core.get_time_condition!(scope, tc.id).override == nil
  end

  test "another company's admin sees none of it", %{conn: conn, write: write, admin: admin} do
    {false, %{"change_id" => id}} =
      tool(conn, write, "create_dial_rule", %{"pattern" => "+.", "action" => "block"})

    other = Core.scope_for(user_fixture(tenant_fixture()))
    assert Core.get_agent_change(other, id) == nil
    assert Core.list_agent_changes(other) == []
    assert {:error, :not_found} = Core.reject_agent_change(other, id, admin)
  end

  test "a revoked key's approved change is refused", %{conn: conn, scope: scope, admin: admin} do
    {key, token} = api_key_fixture(scope, ["read", "write"])

    {false, %{"change_id" => id}} =
      tool(conn, token, "create_dial_rule", %{"pattern" => "+.", "action" => "block"})

    Core.revoke_api_key(scope, key.id, admin)

    assert {:ok, %{state: "failed"}} =
             Core.approve_agent_change(
               scope,
               id,
               admin,
               &Writes.apply_change(&1, @from, admin.name)
             )

    assert Core.list_dial_rules(scope) == []
  end
end
