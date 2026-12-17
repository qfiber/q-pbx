defmodule QPBX.Core.AgentsTest do
  @moduledoc "Queue agents: their status, its periods, the phone's toggles and lamps."
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.AgentSession

  @actor {:system, "test"}

  setup do
    tenant = tenant_fixture()
    scope = Core.scope_for(user_fixture(tenant, "tenant_admin"))
    {:ok, a} = Core.create_extension(scope, %{number: "101", name: "Dana"}, @actor)
    {:ok, b} = Core.create_extension(scope, %{number: "102", name: "Lior"}, @actor)

    {:ok, q} =
      Core.create_queue(scope, %{name: "Sales", members: [%{extension_id: a.id}]}, @actor)

    %{tenant: tenant, scope: scope, a: a.id, b: b.id, q: q}
  end

  defp periods(id),
    do:
      Repo.all(
        from(p in AgentSession, where: p.extension_id == ^id, order_by: p.started_at)
        |> select([p], {p.status, p.reason, is_nil(p.ended_at)})
      )

  test "a pause's reason is one of the company's own; one taken off the list keeps its period",
       c do
    assert {:ok, _} = set(c, %{status: "paused", reason: "lunch"})
    {:ok, _} = Core.save_call_settings(c.scope, %{pause_reasons: ["School run"]}, @actor)
    assert %{reason: "lunch"} = Core.get_agent(c.scope, c.a)
    assert {:error, %Ecto.Changeset{}} = set(c, %{status: "paused", reason: "break"})
    assert {:ok, %{reason: "School run"}} = set(c, %{status: "paused", reason: "School run"})
  end

  test "available until changed; each change a period, announced; the same status again nothing",
       c do
    assert [%{id: id, number: "101", status: "available", since: nil, queues: [%{name: "Sales"}]}] =
             Core.list_agents(c.scope)

    assert id == c.a
    QPBX.Events.subscribe(QPBX.Events.AgentStatusChanged)
    lunch = %{status: "paused", reason: "lunch"}
    assert {:ok, %{status: "paused", since: %DateTime{}}} = set(c, lunch)

    assert_receive {:event,
                    %{extension_id: ^id, extension: "101", status: "paused", reason: "lunch"}}

    assert {:ok, %{status: "paused"}} = set(c, lunch)
    refute_receive {:event, %{extension_id: ^id}}, 50
    assert {:ok, %{status: "available", reason: nil}} = set(c, %{status: "available"})
    assert periods(c.a) == [{"paused", "lunch", false}, {"available", nil, true}]
    assert [%{status: "available"}] = Core.list_agents(c.scope)

    assert Enum.count(
             Core.list_audit_logs(tenant_id: c.tenant.id),
             &(&1.action == "agent.status")
           ) == 2
  end

  defp set(c, attrs), do: Core.set_agent_status(c.scope, c.a, attrs, @actor)

  test "refused: not an agent, another organization's, an unknown status, a reason without a pause",
       c do
    off = %{status: "logged_out"}
    assert {:error, :not_found} = Core.set_agent_status(c.scope, c.b, off, @actor)
    assert {:error, :not_found} = Core.set_agent_status(c.scope, "x", off, @actor)
    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    assert {:error, :not_found} = Core.set_agent_status(other, c.a, off, @actor)
    assert Core.list_agents(other) == []
    assert {:error, %Ecto.Changeset{}} = set(c, %{status: "asleep"})
    assert {:error, %Ecto.Changeset{}} = set(c, %{status: "logged_out", reason: "lunch"})
    assert periods(c.a) == []
  end

  test "the phone's keys: login on and off; a pause by reason, ended by itself or by no reason",
       c do
    press = &Core.toggle_agent(c.scope, c.a, &1, @actor)
    assert {:ok, %{status: "paused", reason: "break"}} = press.({:pause, "break"})
    assert {:ok, %{status: "paused", reason: "lunch"}} = press.({:pause, "lunch"})
    assert {:ok, %{status: "available"}} = press.({:pause, "lunch"})
    assert {:ok, %{status: "paused", reason: nil}} = press.({:pause, nil})
    assert {:ok, %{status: "available"}} = press.({:pause, nil})
    assert {:ok, %{status: "logged_out"}} = press.(:login)
    assert {:error, :logged_out} = press.({:pause, nil})
    assert {:ok, %{status: "available"}} = press.(:login)
  end

  test "lamps: the login code and the pause code with the agent's number, the tenant's own codes",
       c do
    d = c.tenant.sip_domain
    assert Core.agent_lamps(c.tenant.id) == [{"*45101", d, true}, {"*46101", d, false}]
    {:ok, _} = set(c, %{status: "paused"})
    {:ok, _} = Core.save_feature_codes(c.scope, %{"agent_login" => "*55"}, @actor)
    assert Core.agent_lamps(c.tenant.id) == [{"*55101", d, true}, {"*46101", d, true}]
    {:ok, _} = set(c, %{status: "logged_out"})
    assert Core.agent_lamps(c.tenant.id) == [{"*55101", d, false}, {"*46101", d, false}]
    assert c.tenant.id in Core.agent_tenant_ids()
  end
end
