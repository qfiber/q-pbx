defmodule QPBX.Core.ResellerNumbersTest do
  @moduledoc "A reseller's numbers (R-4): given by the platform within its limit, given on to its own companies and taken back, nobody else's, under row-level security."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.{Did, Scope}

  @actor {:system, "test"}
  @platform %Scope{kind: :platform}

  setup do
    plan = plan_fixture()
    {r, admin} = reseller_admin_fixture(%{plan_ids: [plan.id], max_numbers: 2})

    {:ok, trunk} =
      Core.create_trunk(
        @platform,
        %{name: "Carrier", auth_mode: "ip", addresses: [%{host: "192.0.2.44"}]},
        @actor
      )

    {:ok, t} =
      Core.update_tenant(tenant_fixture(), %{plan_id: plan.id, reseller_id: r.id}, @actor)

    %{r: r, admin: admin, scope: Core.scope_for(admin), t: t, trunk: trunk, plan: plan}
  end

  defp did(c, n, attrs \\ %{}) do
    Core.create_did(
      @platform,
      Map.merge(%{number: "+97231234#{n}", trunk_id: c.trunk.id}, attrs),
      @actor
    )
  end

  test "given to its company and taken back into the pool, its destination cleared", c do
    {:ok, d} = did(c, "001", %{reseller_id: c.r.id})
    {:ok, backup} = did(c, "002", %{alias_of_id: d.id})
    assert backup.reseller_id == c.r.id

    {:ok, d} = Core.assign_reseller_did(c.scope, d.id, c.t.id, c.admin)
    assert d.tenant_id == c.t.id and d.reseller_id == c.r.id
    assert Repo.get(Did, backup.id).tenant_id == c.t.id
    assert Core.assign_reseller_did(c.scope, backup.id, nil, c.admin) == {:error, :backup_number}

    tenant = %Scope{kind: :tenant, tenant_id: c.t.id}
    {:ok, d} = Core.set_did_destination(tenant, d, %{destination_type: "hangup"}, @actor)
    {:ok, d} = Core.assign_reseller_did(c.scope, d.id, nil, c.admin)
    assert {d.tenant_id, d.reseller_id, d.destination_type} == {nil, c.r.id, nil}
    assert Enum.any?(Core.list_reseller_audit_logs(c.scope), &(&1.action == "did.update"))
  end

  test "never another's number or company", c do
    {:ok, mine} = did(c, "001", %{reseller_id: c.r.id})
    {:ok, theirs} = did(c, "002")
    foreign = tenant_fixture()

    assert [%{id: id}] = Core.list_dids(c.scope)
    assert id == mine.id
    Scope.run(c.scope, fn -> assert Repo.all(from d in Did, select: d.id) == [mine.id] end)

    for {d, t} <- [{theirs, c.t}, {mine, foreign}] do
      assert_raise Ecto.NoResultsError, fn ->
        Core.assign_reseller_did(c.scope, d.id, t.id, c.admin)
      end
    end
  end

  test "its limit holds however a number reaches it, backup numbers counted", c do
    {:ok, main} = did(c, "001")
    {:ok, _} = did(c, "002", %{alias_of_id: main.id})
    {:ok, _} = did(c, "003", %{tenant_id: c.t.id})

    assert {:error, cs} = Core.update_did(@platform, main, %{reseller_id: c.r.id}, @actor)
    assert errors_on(cs).reseller_id == ["the reseller's limit of 2 numbers is reached"]
    {:ok, _} = did(c, "004", %{reseller_id: c.r.id})
    assert {:error, _} = did(c, "005", %{tenant_id: c.t.id})
  end

  test "a company's number is in its reseller's pool, wherever the company goes", c do
    {:ok, d} = did(c, "001", %{tenant_id: c.t.id})
    assert d.reseller_id == c.r.id
    {other, _} = reseller_admin_fixture(%{plan_ids: [c.plan.id]})

    assert {:error, cs} = Core.update_did(@platform, d, %{reseller_id: other.id}, @actor)
    assert errors_on(cs).reseller_id == ["is not the reseller of its organization"]

    {:ok, t} = Core.update_tenant(c.t, %{reseller_id: other.id}, @actor)
    assert Repo.get(Did, d.id).reseller_id == other.id

    {:ok, _} = Core.delete_tenant(t, @actor)
    assert %{tenant_id: nil, reseller_id: rid} = Repo.get(Did, d.id)
    assert rid == other.id
  end
end
