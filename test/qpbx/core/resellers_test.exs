defmodule QPBX.Core.ResellersTest do
  @moduledoc "Resellers (R-1): made and changed by the platform, audited; their companies kept to their plans; slugs shared with companies; not deleted while they have companies."
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.AuditLog

  @actor {:system, "test"}

  test "a reseller's companies stay on its plans" do
    [a, b] = [plan_fixture(), plan_fixture()]

    {:ok, r} =
      Core.create_reseller(
        %{name: "Acme Telecom", slug: "acme-telecom", plan_ids: [a.id], max_tenants: 5},
        @actor
      )

    assert Repo.get_by!(AuditLog, action: "reseller.create").target_id == r.id

    t = tenant_fixture(%{plan_id: b.id})
    assert {:error, cs} = Core.update_tenant(t, %{reseller_id: r.id}, @actor)
    assert errors_on(cs).plan_id == ["is not one of the reseller's plans"]

    {:ok, t} = Core.update_tenant(t, %{reseller_id: r.id, plan_id: a.id}, @actor)
    assert t.reseller_id == r.id
    assert [%{id: id}] = Core.reseller_tenants(r)
    assert id == t.id
    assert [{%{id: rid}, 1}] = Core.list_resellers()
    assert rid == r.id

    assert {:error, cs} = Core.update_tenant(t, %{plan_id: b.id}, @actor)
    assert errors_on(cs).plan_id == ["is not one of the reseller's plans"]

    assert {:error, cs} = Core.update_reseller(r, %{plan_ids: [b.id]}, @actor)
    assert errors_on(cs).plan_ids == ["one of its organizations is on a plan you took away"]
    {:ok, r} = Core.update_reseller(r, %{plan_ids: [a.id, b.id]}, @actor)

    assert Core.delete_reseller(r, @actor) == {:error, :has_tenants}
    {:ok, _} = Core.update_tenant(t, %{reseller_id: nil}, @actor)
    {:ok, _} = Core.delete_reseller(r, @actor)
    assert Repo.get_by!(AuditLog, action: "reseller.delete").changes["slug"] == "acme-telecom"
  end

  test "slugs: one name under the base domain for a company or a reseller, fixed once made" do
    t = tenant_fixture()
    assert {:error, cs} = Core.create_reseller(%{name: "R", slug: t.slug}, @actor)
    assert errors_on(cs).slug == ["is in use"]
    assert {:error, cs} = Core.create_reseller(%{name: "R", slug: "www"}, @actor)
    assert errors_on(cs).slug == ["is used by the platform; choose another"]

    assert {:error, cs} =
             Core.create_reseller(
               %{name: "R", slug: "resells", plan_ids: [Ecto.UUID.generate()]},
               @actor
             )

    assert errors_on(cs).plan_ids == ["has an invalid entry"]
    {:ok, r} = Core.create_reseller(%{name: "R", slug: "resells"}, @actor)

    assert {:error, cs} = Core.update_reseller(r, %{slug: "other"}, @actor)
    assert errors_on(cs).slug == ["cannot change after it is created"]

    assert {:error, cs} =
             Core.create_tenant(
               %{
                 name: "X",
                 slug: "resells",
                 timezone: "UTC",
                 locale: "en",
                 plan_id: plan_fixture().id
               },
               @actor
             )

    assert "is in use" in errors_on(cs).slug
    assert {:error, cs} = Core.update_reseller(r, %{max_tenants: -1}, @actor)
    assert errors_on(cs).max_tenants == ["must be greater than or equal to 0"]
  end
end
