defmodule QPBX.Web.ResellerNumbersTest do
  @moduledoc "Numbers given to a reseller on the platform's page (or by CSV), and on to an organization on the reseller's."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.Scope

  @actor {:system, "test"}
  @platform %Scope{kind: :platform}

  test "from the platform to the reseller to its organization", %{conn: conn} do
    plan = plan_fixture()
    {r, admin} = reseller_admin_fixture(%{plan_ids: [plan.id], max_numbers: 1})

    {:ok, t} =
      Core.update_tenant(
        tenant_fixture(%{name: "Dental"}),
        %{plan_id: plan.id, reseller_id: r.id},
        @actor
      )

    tenant_fixture(%{name: "Someone Else"})

    {:ok, trunk} =
      Core.create_trunk(
        @platform,
        %{name: "Carrier", auth_mode: "ip", addresses: [%{host: "192.0.2.44"}]},
        @actor
      )

    [a, b] =
      for n <- ["+97231234001", "+97231234002"] do
        {:ok, d} = Core.create_did(@platform, %{number: n, trunk_id: trunk.id}, @actor)
        d
      end

    {platform, _} = signed_in(conn, platform_admin_fixture())
    {:ok, view, _} = live(platform, ~p"/platform/numbers")

    pick =
      &(view |> element("#assign-#{&1.id}") |> render_change(%{tenant_id: "reseller:#{r.id}"}))

    pick.(a)
    assert Core.get_did!(@platform, a.id).reseller_id == r.id
    assert pick.(b) =~ "limit of 1 numbers"

    {mine, _} = signed_in(build_conn(), admin)
    {:ok, view, html} = live(mine, ~p"/reseller/numbers")
    assert html =~ a.number and not (html =~ b.number) and not (html =~ "Someone Else")
    view |> element("#assign-#{a.id}") |> render_change(%{tenant_id: t.id})
    assert Core.get_did!(@platform, a.id).tenant_id == t.id
  end

  test "a CSV row names the reseller" do
    {r, _} = reseller_admin_fixture()

    {:ok, _} =
      Core.create_trunk(
        @platform,
        %{name: "Carrier", auth_mode: "ip", addresses: [%{host: "192.0.2.44"}]},
        @actor
      )

    csv = "number,trunk,reseller\n+97231234001,Carrier,#{r.slug}\n+97231234002,Carrier,nobody\n"
    {:ok, _} = QPBX.Migration.csv_import(:numbers, @platform, csv, @actor)
    assert [%{number: "+97231234001", reseller_id: id}] = Core.list_dids(@platform)
    assert id == r.id
  end
end
