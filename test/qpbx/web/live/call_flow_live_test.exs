defmodule QPBX.Web.CallFlowLiveTest do
  @moduledoc "The call-flow page: the tree, a drop, click to place, clearing a branch."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "t"}

  defp signed_in(conn, account) do
    secret = Core.new_totp_secret()
    {:ok, account} = Core.enable_totp(account, secret, totp_code(secret, -1))
    QPBX.Repo.update!(Ecto.Changeset.change(account, totp_last_used_at: ~U[2000-01-01 00:00:00Z]))
    conn = post(conn, ~p"/login", login: %{email: account.email, password: password()})
    {recycle(post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)})), account}
  end

  test "drop, click to place and clear change the number's routing", %{conn: conn} do
    t = tenant_fixture()
    {conn, admin} = signed_in(conn, user_fixture(t, "tenant_admin"))
    s = Core.scope_for(admin)
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "Dana"}, @actor)
    {:ok, ivr} = Core.create_ivr(s, %{name: "Main menu"}, @actor)
    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.78"}]},
        @actor
      )

    {:ok, did} =
      Core.create_did(p, %{number: "+97221230001", trunk_id: trunk.id, tenant_id: t.id}, @actor)

    {:ok, _, html} = live(conn, ~p"/app/numbers")
    assert html =~ ~s(id="flow-#{did.id}")

    {:ok, view, html} = live(conn, ~p"/app/numbers/#{did.id}/flow")
    assert html =~ "Nowhere yet"

    slot = Jason.encode!(["did", did.id])

    render_hook(view, "assign", %{
      "slot" => slot,
      "dest" => Jason.encode!(%{type: "ivr", id: ivr.id})
    })

    assert %{destination_type: "ivr"} = Core.get_did!(s, did.id)
    html = render(view)
    assert html =~ "Main menu" and html =~ "Drop here to add a key"

    # Click an item, then the IVR's "add a key".
    view |> element("#item-extension-#{ext.id}") |> render_click()
    add = Jason.encode!(["ivr_add", ivr.id])
    render_click(view, "place", %{"slot" => add})
    assert [%{key: "1", type: "extension"}] = Core.get_ivr!(s, ivr.id).options
    assert render(view) =~ "Key 1"

    render_click(view, "clear", %{"slot" => Jason.encode!(["ivr_key", ivr.id, "1"])})
    assert [] = Core.get_ivr!(s, ivr.id).options

    # Forged branch names are refused.
    assert render_click(view, "clear", %{"slot" => Jason.encode!(["tenant", t.id])}) =~
             "not known"
  end
end
