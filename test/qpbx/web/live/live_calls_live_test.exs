defmodule QPBX.Web.LiveCallsLiveTest do
  @moduledoc "Live calls: a company's own (hang up, transfer), and the platform's list of all."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures

  setup :sign_in_tenant_admin

  # A stand-in for a call process: registered under its id, answers :summary until stopped.
  defp fake_call(tenant_id, from, to) do
    id = Ecto.UUID.generate()
    me = self()

    pid =
      spawn_link(fn ->
        {:ok, _} = Registry.register(QPBX.Telephony.Registry, id, nil)
        send(me, :registered)

        summary = %{
          call_id: id,
          tenant_id: tenant_id,
          direction: "inbound",
          from: from,
          to: to,
          extension_id: nil,
          answered: true,
          recording: false,
          started_at: DateTime.add(DateTime.utc_now(), -65)
        }

        answer = fn answer ->
          receive do
            {:"$gen_call", from, :summary} ->
              GenServer.reply(from, summary)
              answer.(answer)

            :stop ->
              :ok
          end
        end

        answer.(answer)
      end)

    assert_receive :registered
    on_exit(fn -> send(pid, :stop) end)
    id
  end

  test "a company sees its own calls only; an ended call says so", %{conn: conn, tenant: t} do
    {:ok, view, html} = live(conn, ~p"/app/live-calls")
    assert html =~ "No calls right now."

    mine = fake_call(t.id, "+97221234567", "101")
    theirs = fake_call(tenant_fixture().id, "+97229999999", "102")
    send(view.pid, :tick)
    assert has_element?(view, "#live-#{mine}", "+97221234567")
    assert has_element?(view, "#live-#{mine}", "Talking")
    assert has_element?(view, "#live-#{mine}", "1:05")
    refute has_element?(view, "#live-#{theirs}")

    # Another company's call by its id: not found, as if it had ended.
    assert render_click(view, "hangup", %{"id" => theirs}) =~ "That call has ended."

    assert view
           |> form("#transfer-#{mine}", transfer: %{to: "101 & reload"})
           |> render_submit() =~ "Transfer to an extension"
  end

  test "the platform lists every company's calls with the company's name", %{
    conn: conn,
    tenant: t
  } do
    id = fake_call(t.id, "+97221234567", "101")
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
