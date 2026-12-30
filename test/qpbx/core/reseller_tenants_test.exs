defmodule QPBX.Core.ResellerTenantsTest do
  @moduledoc "A reseller's own companies (R-2): within its plans and limits, nobody else's, under row-level security; the platform's suspension stays; its audit log."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.{AuditLog, Extension, Reseller, Scope, Tenant}
  alias QPBX.Telephony.Admission

  @actor {:system, "test"}

  defp attrs(plan),
    do: %{
      "name" => "Dental",
      "slug" => "d#{System.unique_integer([:positive])}",
      "timezone" => "Etc/UTC",
      "locale" => "en",
      "plan_id" => plan.id
    }

  defp person,
    do: %{"name" => "Dana", "email" => "d#{System.unique_integer([:positive])}@x.test"}

  defp setup_reseller(limits \\ %{}) do
    plan = plan_fixture(%{max_extensions: 10})
    {r, admin} = reseller_admin_fixture(Map.merge(%{plan_ids: [plan.id]}, limits))
    %{plan: plan, reseller: r, admin: admin, scope: Core.scope_for(admin)}
  end

  test "created within its plans and its number of companies, whatever else is sent" do
    %{plan: plan, admin: admin, scope: s, reseller: r} = setup_reseller(%{max_tenants: 1})
    {other, _} = reseller_admin_fixture()

    assert {:error, :tenant, cs} =
             Core.create_reseller_tenant(s, attrs(plan_fixture()), person(), admin)

    assert errors_on(cs).plan_id == ["is not one of the reseller's plans"]

    {:ok, %{tenant: t}} =
      Core.create_reseller_tenant(
        s,
        Map.merge(attrs(plan), %{
          "reseller_id" => other.id,
          "limit_overrides" => %{"max_extensions" => 999}
        }),
        person(),
        admin
      )

    assert t.reseller_id == r.id and t.limit_overrides == %{}
    assert {:error, :tenant, cs} = Core.create_reseller_tenant(s, attrs(plan), person(), admin)
    assert errors_on(cs).name == ["the reseller's limit of 1 organizations is reached"]
    assert [%{id: id}] = Core.list_reseller_tenants(s)
    assert id == t.id
    assert [%{id: pid}] = Core.list_reseller_plans(s)
    assert pid == plan.id
  end

  test "changed below the plan's limits only; never moved; nobody else's" do
    %{plan: plan, admin: admin, scope: s, reseller: r} = setup_reseller()
    {:ok, %{tenant: t}} = Core.create_reseller_tenant(s, attrs(plan), person(), admin)
    set = &Core.update_reseller_tenant(s, t.id, &1, admin)

    {:ok, t} =
      set.(%{
        "name" => "New",
        "reseller_id" => nil,
        "limit_overrides" => %{"max_extensions" => 5}
      })

    assert t.reseller_id == r.id and t.name == "New"

    for over <- [%{"max_extensions" => 11}, %{"max_extensions" => nil}] do
      assert {:error, cs} = set.(%{"limit_overrides" => over})
      assert errors_on(cs).limit_overrides != []
    end

    # What the platform gave above the plan stays through the reseller's other changes.
    {:ok, _} = Core.update_tenant(t, %{limit_overrides: %{"max_extensions" => 50}}, @actor)
    assert {:ok, _} = set.(%{"name" => "N2", "limit_overrides" => %{"max_extensions" => 50}})

    for foreign <- [tenant_fixture()] do
      assert_raise Ecto.NoResultsError, fn -> Core.get_reseller_tenant!(s, foreign.id) end

      assert_raise Ecto.NoResultsError, fn ->
        Core.update_reseller_tenant(s, foreign.id, %{"name" => "X"}, admin)
      end
    end
  end

  test "row-level security: only its companies and itself, no tenant tables, its audit entries" do
    %{plan: plan, admin: admin, scope: s, reseller: r} = setup_reseller()
    {:ok, %{tenant: t}} = Core.create_reseller_tenant(s, attrs(plan), person(), admin)
    other = tenant_fixture()

    {:ok, _} =
      Core.create_extension(
        %Scope{kind: :tenant, tenant_id: t.id},
        %{number: "101", name: "A"},
        @actor
      )

    Scope.run(s, fn ->
      assert [t.id] == Repo.all(from x in Tenant, select: x.id)
      assert [r.id] == Repo.all(from x in Reseller, select: x.id)
      assert [] == Repo.all(Extension)
      assert Repo.all(from a in AuditLog, distinct: true, select: a.reseller_id) == [r.id]
    end)

    # The setting ends with the scope, also after an error.
    assert {:error, :x} = Scope.run(s, fn -> {:error, :x} end)
    assert Repo.exists?(from x in Tenant, where: x.id == ^other.id)

    log = Core.list_reseller_audit_logs(s)
    assert Enum.any?(log, &(&1.action == "tenant.create" and &1.actor_id == admin.id))
    assert Enum.any?(log, &(&1.action == "extension.create"))
    assert Enum.all?(log, &(&1.tenant_id in [t.id, nil]))
    assert Core.reseller_account_emails(s, [admin.id]) == %{admin.id => admin.email}
    assert Core.reseller_account_emails(s, [user_fixture(other).id]) == %{}
  end

  test "the platform's suspension cannot be lifted or deleted away by the reseller" do
    %{plan: plan, admin: admin, scope: s} = setup_reseller()
    {:ok, %{tenant: t}} = Core.create_reseller_tenant(s, attrs(plan), person(), admin)

    {:ok, t} = Core.suspend(t, admin)
    assert t.suspended_by == "reseller"
    {:ok, t} = Core.resume(t, admin)
    assert t.suspended_by == nil

    {:ok, t} = Core.suspend(t, @actor)
    assert Core.resume(t, admin) == {:error, :suspended_by_platform}
    assert Core.suspend(t, admin) == {:error, :suspended_by_platform}
    assert Core.delete_tenant(t, admin) == {:error, :suspended_by_platform}
    {:ok, _} = Core.resume(t, @actor)
  end

  test "a company moved under it brings its extensions, within the limit" do
    %{plan: plan, reseller: r} = setup_reseller(%{max_extensions: 2})
    t = tenant_fixture(%{plan_id: plan.id})
    scope = %Core.Scope{kind: :tenant, tenant_id: t.id}

    for n <- ~w(101 102 103),
        do: {:ok, _} = Core.create_extension(scope, %{number: n, name: n}, @actor)

    assert {:error, cs} = Core.update_tenant(t, %{reseller_id: r.id}, @actor)
    assert errors_on(cs).name == ["the reseller's limit of 2 extensions is reached"]

    {:ok, _} = Core.update_reseller(r, %{max_extensions: 3}, @actor)
    assert {:ok, %{reseller_id: id}} = Core.update_tenant(t, %{reseller_id: r.id}, @actor)
    assert id == r.id
  end

  test "its limits of extensions and calls hold over all its companies; emergency calls pass" do
    %{plan: plan, admin: admin, scope: s, reseller: r} = setup_reseller(%{max_extensions: 1})

    [a, b] =
      for _ <- 1..2 do
        {:ok, %{tenant: t}} = Core.create_reseller_tenant(s, attrs(plan), person(), admin)
        t
      end

    add =
      &Core.create_extension(
        %Scope{kind: :tenant, tenant_id: &1.id},
        %{number: "101", name: "A"},
        @actor
      )

    assert {:ok, _} = add.(a)
    assert {:error, cs} = add.(b)
    assert errors_on(cs).number == ["your provider's limit of extensions is reached"]

    # A call from before the limit was set counts too.
    assert :ok = Admission.admit_call(Core.telephony_tenant(a.id), :internal, nil)
    {:ok, _} = Core.update_reseller(r, %{max_concurrent_calls: 1}, @actor)
    sb = Core.telephony_tenant(b.id)
    assert {:reject, "NORMAL_CIRCUIT_CONGESTION"} = Admission.admit_call(sb, :inbound, nil)
    assert :ok = Admission.admit_call(sb, :internal, nil, true)
  end
end
