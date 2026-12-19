defmodule QPBX.Web.LiveCallsLiveTest do
  @moduledoc "Live calls: a company's own (hang up, transfer), and the platform's list of all."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures

  setup :sign_in_tenant_admin

  test "a company sees its own calls only; an ended call says so", %{conn: conn, tenant: t} do
    {:ok, view, html} = live(conn, ~p"/app/live-calls")
    assert html =~ "No calls right now."

    mine = live_call_fixture(t.id, "+97221234567", "101")
    theirs = live_call_fixture(tenant_fixture().id, "+97229999999", "102")
    send(view.pid, :tick)
    assert has_element?(view, "#live-#{mine}", "+97221234567")
    assert has_element?(view, "#live-#{mine}", "Talking")
    # Answered 65 s ago (the fixture): a busy machine may draw it a few seconds later.
    assert has_element?(view, "#live-#{mine}", ~r/1:0[5-9]/)
    refute has_element?(view, "#live-#{theirs}")

    # Another company's call by its id: not found, as if it had ended.
    assert render_click(view, "hangup", %{"id" => theirs}) =~ "That call has ended."

    assert view
           |> form("#transfer-#{mine}", transfer: %{to: "101 & reload"})
           |> render_submit() =~ "Transfer to an extension"
  end

  test "listen, whisper, join: offered on an answered call to an admin with an extension (#51)",
       %{
         conn: conn,
         tenant: t,
         scope: scope,
         admin: admin
       } do
    {:ok, e101} =
      QPBX.Core.create_extension(scope, %{number: "101", name: "Agent"}, {:system, "t"})

    call = live_call_fixture(t.id, "+97221234567", "101", %{rung: [e101.id]})

    {:ok, view, _} = live(conn, ~p"/app/live-calls")
    refute has_element?(view, "#listen-#{call}")

    {:ok, _} = QPBX.Core.set_user_extension(scope, admin.id, e101.id, {:system, "t"})
    {:ok, view, _} = live(conn, ~p"/app/live-calls")
    assert has_element?(view, "#whisper-#{call}")
    # Its phone has no device here: the admin is told.
    assert view |> element("#listen-#{call}") |> render_click() =~ "Your extension has no phone."
    end_live_call(call)
  end

  test "an emergency call offers nobody to end, move or listen to it", %{conn: conn, tenant: t} do
    ext = Ecto.UUID.generate()
    id = live_call_fixture(t.id, "101", "100", %{extension_id: ext, emergency: true})
    {:ok, view, _} = live(conn, ~p"/app/live-calls")
    assert has_element?(view, "#live-#{id}", "Emergency call")
    for what <- ~w(transfer hangup listen), do: refute(has_element?(view, "##{what}-#{id}"))
    assert render_click(view, "hangup", %{"id" => id}) =~ "on an emergency call"
    end_live_call(id)
  end

  test "the platform lists every company's calls with the company's name", %{
    conn: conn,
    tenant: t
  } do
    id = live_call_fixture(t.id, "+97221234567", "101")
    admin = platform_admin_fixture()
    {_, key} = api_key_fixture(QPBX.Core.scope_for(admin), ["read", "calls"])

    assert %{"data" => [%{"call_id" => ^id, "tenant_id" => tid}]} =
             conn
             |> put_req_header("authorization", "Bearer " <> key)
             |> get(~p"/v1/calls/live")
             |> json_response(200)

    assert tid == t.id
    {conn, _} = signed_in(conn, admin)
    {:ok, view, _} = live(conn, ~p"/platform/calls")
    assert has_element?(view, "#live-#{id}", t.name)
    refute has_element?(view, "#transfer-#{id}")
    assert has_element?(view, "#live-#{id} a[href='/platform/calls/#{id}']")
    # Found in any company (no FreeSWITCH here to take the hang-up).
    assert render_click(view, "hangup", %{"id" => id}) =~ "did not take it"
    assert render_click(view, "hangup", %{"id" => Ecto.UUID.generate()}) =~ "has ended"

    assert view |> form("#open-call", call: %{id: id}) |> render_submit() ==
             {:error, {:live_redirect, %{kind: :push, to: "/platform/calls/#{id}"}}}
  end
end
