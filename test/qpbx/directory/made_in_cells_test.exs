defmodule QPBX.Directory.MadeInCellsTest do
  @moduledoc "A directory that is no cell makes no company and no number, by the portal, the API or an import."
  use QPBX.Web.ConnCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Core.{Did, Scope, Tenant}

  @moduletag :capture_log
  @actor {:system, "t"}
  @platform %Scope{kind: :platform}

  setup do
    plan = plan_fixture()
    {:ok, r} = Core.create_reseller(%{name: "R", slug: "rs", plan_ids: [plan.id]}, @actor)
    trunk = %{name: "Carrier", auth_mode: "ip", addresses: [%{host: "192.0.2.44"}]}
    {:ok, trunk} = Core.create_trunk(@platform, trunk, @actor)
    # From before it became the directory.
    old = tenant_fixture()
    {:ok, did} = Core.create_did(@platform, %{number: "+97225550100", trunk_id: trunk.id}, @actor)
    DirectoryNginx.setup_directory()
    %{r: r, plan: plan, trunk: trunk, old: old, did: did}
  end

  defp refused({:error, :tenant, cs}, field), do: refused({:error, cs}, field)

  defp refused({:error, %Ecto.Changeset{} = cs}, field) do
    assert {text, _} = cs.errors[field]
    assert text =~ "in a cell, not on the directory"
  end

  test "each way to make one is refused, with the reason", c do
    company = %{"name" => "New", "slug" => "new", "timezone" => "UTC", "plan_id" => c.plan.id}
    admin = %{"email" => "a@example.com", "name" => "A"}
    number = %{"number" => "+97225550101", "trunk_id" => c.trunk.id}
    reseller = %Scope{kind: :reseller, reseller_id: c.r.id}

    refused(Core.create_tenant(company, @actor), :name)
    refused(Core.create_tenant_with_admin(company, admin, @actor), :name)
    refused(Core.create_reseller_tenant(reseller, company, admin, @actor), :name)
    refused(Core.create_did(@platform, number, @actor), :number)

    token = api_token_fixture(@platform, ["admin", "read", "write"])

    for {path, body} <- [
          {"/v1/tenants", Map.put(company, "admin", admin)},
          {"/v1/numbers", number}
        ] do
      reply =
        build_conn()
        |> put_req_header("authorization", "Bearer " <> token)
        |> put_req_header("content-type", "application/json")
        |> post(path, Jason.encode!(body))

      assert response(reply, 422) =~ "in a cell, not on the directory"
    end

    csv = "number,trunk\n+97225550102,Carrier\n"
    {:ok, report} = QPBX.Migration.csv_import(:numbers, @platform, csv, @actor)
    assert inspect(report, limit: :infinity) =~ "in a cell, not on the directory"
    assert {Repo.aggregate(Tenant, :count), Repo.aggregate(Did, :count)} == {1, 1}
  end

  test "those there already are read, changed and deleted", c do
    assert [_] = Core.list_tenants()
    assert {:ok, _} = Core.update_tenant(c.old, %{name: "Other"}, @actor)
    assert {:ok, did} = Core.update_did(@platform, c.did, %{tenant_id: c.old.id}, @actor)
    assert {:ok, _} = Core.delete_did(@platform, did, @actor)
  end

  test "a directory that is a cell too makes them" do
    DirectoryNginx.join()
    assert Directory.enabled?()
    assert %Tenant{} = tenant_fixture()
  end
end
