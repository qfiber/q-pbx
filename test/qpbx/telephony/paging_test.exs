defmodule QPBX.Telephony.PagingTest do
  @moduledoc "Paging groups and the intercom codes: who is called and how; the page and the API."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.DataCase, only: [errors_on: 1]
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.TelephonySnapshot
  alias QPBX.Telephony.{Paging, Router}

  @actor {:system, "test"}

  setup :sign_in_tenant_admin

  setup %{scope: scope} do
    exts =
      for {n, kinds} <- [
            {"101", ~w(desk_phone)},
            {"102", ~w(desk_phone softphone)},
            {"103", ~w(desk_phone)},
            {"104", ~w(mobile)}
          ],
          into: %{} do
        {:ok, e} = Core.create_extension(scope, %{number: n, name: "Ext #{n}"}, @actor)

        for k <- kinds,
            do:
              {:ok, _, _} =
                Core.add_device(scope, e, %{label: String.replace(k, "_", ""), kind: k}, @actor)

        {n, e}
      end

    %{exts: exts}
  end

  defp group(c, numbers, attrs \\ %{}) do
    ids = Enum.map(numbers, &c.exts[&1].id)
    attrs = Map.merge(%{name: "Warehouse", number: "700", extension_ids: ids}, attrs)
    Core.create_paging_group(c.scope, attrs, @actor)
  end

  # 101 dials `target`.
  defp dial(c, target, in_use \\ []) do
    ctx = %{
      tenant: TelephonySnapshot.tenant(c.tenant.id),
      platform: %{
        trunks: %{},
        emergency: [],
        classes: [],
        home_class: "local",
        abroad_class: "international"
      },
      dids: %{},
      in_use: MapSet.new(in_use)
    }

    login = hd(ctx.tenant.extensions |> Enum.find(&(&1.number == "101")) |> Map.get(:devices))

    Router.plan(
      %{
        source: :device,
        destination: target,
        tenant_id: c.tenant.id,
        auth_user: login.sip_credential.username
      },
      ctx
    )
  end

  defp called(%{op: :page, legs: legs}),
    do: for(l <- legs, do: Regex.run(~r/qpbx_callee=(\d+)/, l) |> List.last())

  test "a group: its desk phones, not the caller's own, nor one on a call or do not disturb", c do
    {:ok, _} = group(c, ~w(101 102 103 104))
    action = dial(c, "700")
    assert called(action) == ["102", "103"]

    assert Enum.all?(
             action.legs,
             &(&1 =~ "sip_h_Call-Info=<sip:#{c.tenant.sip_domain}>;answer-after=0")
           )

    assert called(dial(c, "700", [c.exts["102"].id])) == ["103"]
    {:ok, _} = Core.update_extension(c.scope, c.exts["103"], %{dnd: true}, @actor)
    assert called(dial(c, "700")) == ["102"]
    assert %{op: :reject, cause: "USER_BUSY"} = dial(c, "700", [c.exts["102"].id])
  end

  test "one extension: one way by *48, both ways by *47 without its forwarding or voicemail", c do
    assert called(dial(c, "*48102")) == ["102"]
    assert %{op: :reject} = dial(c, "*48104")
    assert %{op: :reject, cause: "UNALLOCATED_NUMBER"} = dial(c, "*48999")
    assert %{op: :reject, cause: "UNALLOCATED_NUMBER"} = dial(c, "*48")

    {:ok, _} = Core.update_extension(c.scope, c.exts["102"], %{forward_always: "103"}, @actor)
    assert %{op: :dial, dial: dial, ext_number: "102"} = action = dial(c, "*47102")
    assert dial =~ "answer-after=0"
    # Both its devices: whichever answers.
    assert length(String.split(dial, "qpbx_callee=102")) == 3
    assert %{no_answer: %{op: :reject}, busy: %{op: :reject}} = action

    assert %{op: :reject, cause: "USER_BUSY"} = dial(c, "*47102", [c.exts["102"].id])
    assert %{op: :reject, cause: "USER_BUSY"} = dial(c, "*47101")
    assert %{op: :reject, cause: "UNALLOCATED_NUMBER"} = dial(c, "*47999")
  end

  test "the caller's steps: every phone muted and a leg of this call; the page ends with the caller" do
    id = Ecto.UUID.generate()
    apps = Paging.apps(["{a=1,b=2}[c=3]sofia/x", "{a=1}[c=4]sofia/y"], id, "t-1", "101")

    assert [{"conference_set_auto_outcall", one}, {"conference_set_auto_outcall", _}] =
             Enum.filter(apps, &(elem(&1, 0) == "conference_set_auto_outcall"))

    assert "{" <> _ = one
    assert one =~ "outcall_flags=mute" and one =~ "originating_leg_uuid=#{id}"
    assert one =~ "qpbx_tenant=t-1" and not (one =~ "|")
    assert {"set", "conference_auto_outcall_delimiter=|"} in apps

    assert [{"conference", "page-#{id}@page+flags{endconf}"}, {"hangup", "NORMAL_CLEARING"}] ==
             Enum.take(apps, -2)
  end

  test "its number is nobody else's, its extensions the tenant's own", c do
    {:ok, g} = group(c, ~w(102))
    assert {:error, cs} = group(c, [], %{number: "101", name: "Other"})
    assert %{number: ["is already in use"]} = errors_on(cs)
    assert {:error, cs} = Core.create_extension(c.scope, %{number: "700", name: "X"}, @actor)
    assert %{number: ["is already in use"]} = errors_on(cs)
    assert {:error, cs} = group(c, [], %{number: nil, name: "Other"})
    assert %{number: [_]} = errors_on(cs)

    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    attrs = %{name: "W", number: "700", extension_ids: [c.exts["102"].id]}
    assert {:error, cs} = Core.create_paging_group(other, attrs, @actor)
    assert %{extension_ids: [_]} = errors_on(cs)
    assert Core.list_paging_groups(other) == []
    assert_raise Ecto.NoResultsError, fn -> Core.get_paging_group!(other, g.id) end
  end

  test "a deleted extension is skipped, and its group can still be renamed", c do
    {:ok, g} = group(c, ~w(102 103))
    {:ok, _} = Core.delete_extension(c.scope, c.exts["102"], @actor)
    assert called(dial(c, "700")) == ["103"]
    assert {:ok, %{name: "Yard"}} = Core.update_paging_group(c.scope, g, %{name: "Yard"}, @actor)
  end

  test "the page: a new group, its extensions changed, removed", c do
    {:ok, view, html} = live(c.conn, ~p"/app/paging-groups")
    assert html =~ "No paging groups yet." and html =~ "*47"
    view |> element("#new-paging-group") |> render_click()

    ids = for n <- ~w(102 103), do: c.exts[n].id
    params = %{"name" => "Warehouse", "number" => "700", "extension_ids" => [""] ++ ids}
    html = view |> form("#paging-group-form", paging_group: params) |> render_submit()
    assert html =~ "Warehouse saved."
    [g] = Core.list_paging_groups(c.scope)
    assert g.extension_ids == ids

    {:ok, view, _} = live(c.conn, ~p"/app/paging-groups/#{g.id}")
    assert has_element?(view, "input[value='#{hd(ids)}'][checked]")
    # Every box cleared.
    render_submit(view, "save", %{"paging_group" => %{"extension_ids" => [""]}})
    assert Core.get_paging_group!(c.scope, g.id).extension_ids == []

    assert view |> element("#delete-#{g.id}") |> render_click() =~ "Warehouse removed."
    assert Core.list_paging_groups(c.scope) == []
  end

  test "the API", c do
    token = api_token_fixture(c.scope, ["read", "write"])
    conn = put_req_header(build_conn(), "authorization", "Bearer " <> token)
    ids = [c.exts["102"].id]

    assert %{"data" => %{"id" => id, "extension_ids" => ^ids}} =
             conn
             |> post("/v1/paging-groups", %{name: "W", number: "700", extension_ids: ids})
             |> json_response(201)

    assert %{"data" => %{"number" => "701"}} =
             conn |> patch("/v1/paging-groups/#{id}", %{number: "701"}) |> json_response(200)

    assert %{"data" => [_]} = conn |> get("/v1/paging-groups") |> json_response(200)
    assert conn |> post("/v1/paging-groups", %{name: "X"}) |> json_response(422)
    assert conn |> delete("/v1/paging-groups/#{id}") |> response(204)
  end
end
