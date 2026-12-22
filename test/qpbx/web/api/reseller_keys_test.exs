defmodule QPBX.Web.Api.ResellerKeysTest do
  @moduledoc "A reseller's API key (R-7): its companies, numbers, plans and log by itself; inside one company with X-Tenant; nothing of the platform or of others."
  use QPBX.Web.ConnCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Repo}
  alias QPBX.Core.{ApiKey, Scope}

  @actor {:system, "test"}
  @all ~w(read write calls fax admin)

  setup do
    plan = plan_fixture()
    {r, admin} = reseller_admin_fixture(%{plan_ids: [plan.id]})
    scope = Core.scope_for(admin)
    {key, token} = api_key_fixture(scope, @all)

    t = company(plan, r)
    %{plan: plan, reseller: r, admin: admin, scope: scope, key: key, token: token, t: t}
  end

  defp company(plan, r),
    do:
      tenant_fixture()
      |> Core.update_tenant(%{plan_id: plan.id, reseller_id: r.id}, @actor)
      |> elem(1)

  defp api(token, method, path, body \\ nil, headers \\ []) do
    conn =
      Enum.reduce(
        [{"authorization", "Bearer " <> token}, {"content-type", "application/json"} | headers],
        build_conn(),
        fn {k, v}, c -> put_req_header(c, k, v) end
      )

    conn = dispatch(conn, QPBX.Web.Endpoint, method, path, body && Jason.encode!(body))
    {conn.status, if(conn.resp_body != "", do: Jason.decode!(conn.resp_body))}
  rescue
    # The endpoint answers 404 to it; the test client raises.
    Ecto.NoResultsError -> {404, nil}
  end

  defp in_company(t), do: [{"x-tenant", t.id}]

  test "by itself: only what is opened to it", %{token: token, t: t, reseller: r} do
    assert {200, %{"data" => %{"kind" => "reseller"}}} = api(token, :get, "/v1/me")

    # Every operation not opened to resellers, the open-to-all ones too, is refused.
    for %{path: "/v1" <> _ = path, verb: verb, plug: plug, plug_opts: action} <-
          QPBX.Web.Router.__routes__(),
        function_exported?(plug, :operation, 1),
        op = plug.operation(action),
        !op[:reseller] do
      path = String.replace(path, ~r/:\w+/, t.id)
      assert {403, %{"error" => %{"code" => "wrong_key_kind"}}} = api(token, verb, path), path
    end

    assert {403, _} = api(token, :get, "/v1/resellers/#{r.id}")
  end

  test "its own companies and plans, nobody else's", %{token: token, t: t, plan: plan} do
    other = tenant_fixture()

    assert {200, %{"data" => [%{"id" => id}]}} = api(token, :get, "/v1/tenants")
    assert id == t.id
    assert {404, _} = api(token, :get, "/v1/tenants/#{other.id}")
    assert {404, _} = api(token, :patch, "/v1/tenants/#{other.id}", %{name: "Mine"})
    assert {404, _} = api(token, :delete, "/v1/tenants/#{other.id}")
    assert {404, _} = api(token, :post, "/v1/tenants/#{other.id}/suspend")
    assert {404, _} = api(token, :get, "/v1/tenants/#{other.id}/users")

    assert {200, %{"data" => [%{"id" => pid}]}} = api(token, :get, "/v1/plans")
    assert pid == plan.id
    assert {404, _} = api(token, :get, "/v1/plans/#{plan_fixture().id}")

    assert {200, %{"data" => %{"name" => "Renamed"}}} =
             api(token, :patch, "/v1/tenants/#{t.id}", %{name: "Renamed", reseller_id: nil})

    above = %{limit_overrides: %{max_extensions: 99_999}}
    assert {422, _} = api(token, :patch, "/v1/tenants/#{t.id}", above)
    assert Core.get_tenant!(t.id).reseller_id == t.reseller_id
  end

  test "what the platform suspended stays so; its own suspension it can lift", %{
    token: token,
    t: t
  } do
    assert {200, _} = api(token, :post, "/v1/tenants/#{t.id}/suspend")
    assert Core.get_tenant!(t.id).suspended_by == "reseller"
    assert {200, _} = api(token, :post, "/v1/tenants/#{t.id}/resume")

    {:ok, _} = Core.suspend(Core.get_tenant!(t.id), @actor)
    assert {422, _} = api(token, :post, "/v1/tenants/#{t.id}/resume")
    assert {422, _} = api(token, :delete, "/v1/tenants/#{t.id}?confirm=#{t.slug}")
    assert {403, _} = api(token, :get, "/v1/extensions", nil, in_company(t))
  end

  test "its numbers: given to its companies only, nothing else changed", %{
    token: token,
    t: t,
    reseller: r
  } do
    platform = %Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        platform,
        %{name: "Carrier", auth_mode: "ip", addresses: [%{host: "192.0.2.45"}]},
        @actor
      )

    attrs = %{number: "+97239999901", trunk_id: trunk.id, reseller_id: r.id}
    {:ok, did} = Core.create_did(platform, attrs, @actor)
    {:ok, _} = Core.create_did(platform, %{number: "+97239999902", trunk_id: trunk.id}, @actor)

    assert {200, %{"data" => [%{"id" => id}]}} = api(token, :get, "/v1/numbers")
    assert id == did.id
    path = "/v1/numbers/#{did.id}"
    assert {400, _} = api(token, :patch, path, %{reseller_id: nil})
    assert {404, _} = api(token, :patch, path, %{tenant_id: tenant_fixture().id})
    assert {200, _} = api(token, :patch, path, %{tenant_id: t.id, number: "+97239999903"})
    assert %{number: "+97239999901", tenant_id: tid} = Core.get_did!(platform, did.id)
    assert tid == t.id
  end

  test "inside a company with X-Tenant: as its key, named with the reseller", %{
    token: token,
    t: t,
    reseller: r
  } do
    body = %{number: "101", name: "Dana"}
    assert {201, _} = api(token, :post, "/v1/extensions", body, in_company(t))

    assert {200, %{"data" => [%{"number" => "101"}]}} =
             api(token, :get, "/v1/extensions", nil, in_company(t))

    assert [%{action: "extension.create", actor_label: label} | _] =
             Core.list_my_audit_logs(%Scope{kind: :tenant, tenant_id: t.id})

    assert label =~ r.name

    # Platform and reseller-only operations are not a company's.
    assert {403, _} = api(token, :get, "/v1/tenants", nil, in_company(t))

    for id <- [tenant_fixture().id, "nonsense"],
        do: assert({404, _} = api(token, :get, "/v1/extensions", nil, [{"x-tenant", id}]))

    # Other keys naming a company are refused, not silently acting wider.
    platform = api_token_fixture(%Scope{kind: :platform}, @all)
    own = api_token_fixture(%Scope{kind: :tenant, tenant_id: t.id}, @all)

    for k <- [platform, own],
        do: assert({400, _} = api(k, :get, "/v1/me", nil, in_company(t)))
  end

  test "an Idempotency-Key repeats a request in the same company only", ctx do
    other = company(ctx.plan, ctx.reseller)
    body = %{number: "101", name: "Dana"}
    send = &api(ctx.token, :post, "/v1/extensions", body, [{"idempotency-key", "k1"} | &1])

    assert {201, first} = send.(in_company(ctx.t))
    assert {201, ^first} = send.(in_company(ctx.t))
    assert {status, _} = send.(in_company(other))
    assert status in [409, 422]
    assert Core.list_extensions(%Scope{kind: :tenant, tenant_id: other.id}) == []
  end

  test "keys and log: each reseller its own; the platform's list has none of them", ctx do
    {_, other} = reseller_admin_fixture()
    {foreign, _} = api_key_fixture(Core.scope_for(other))

    assert {200, %{"data" => [%{"id" => id}]}} = api(ctx.token, :get, "/v1/api-keys")
    assert id == ctx.key.id
    assert {404, _} = api(ctx.token, :delete, "/v1/api-keys/#{foreign.id}")
    refute Enum.any?(Core.list_api_keys(%Scope{kind: :platform}), & &1.reseller_id)

    assert {200, %{"data" => log}} = api(ctx.token, :get, "/v1/audit")
    assert Enum.any?(log, &(&1["action"] == "api_key.create"))

    # Row-level security says the same without the query's own filter.
    assert [%{id: ^id}] = Scope.run(ctx.scope, fn -> Repo.all(ApiKey) end)
    assert {204, _} = api(ctx.token, :delete, "/v1/api-keys/#{id}")
    assert {401, _} = api(ctx.token, :get, "/v1/me")
  end

  test "a suspended reseller's key stops", %{token: token, reseller: r, t: t} do
    {:ok, _} = Core.suspend(r, @actor)
    assert {403, _} = api(token, :get, "/v1/me")
    assert {403, _} = api(token, :get, "/v1/extensions", nil, in_company(t))
  end

  test "a change its agent asked for is applied in that company", %{key: key, t: t} do
    assert {:ok, %{tenant_id: tid}} = Core.api_key_by_id(key.id, t.id)
    assert tid == t.id
    assert {:error, :no_company} = Core.api_key_by_id(key.id, tenant_fixture().id)
    assert {:error, :no_company} = Core.api_key_by_id(key.id, nil)
  end
end
