defmodule QPBX.Web.MobilePushLiveTest do
  @moduledoc "The tenant's Mobile app page: the token (write-only), the wait, the switches; the API."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  defp signed_in(conn, account) do
    secret = Core.new_totp_secret()
    {:ok, account} = Core.enable_totp(account, secret, totp_code(secret, -1))
    QPBX.Repo.update!(Ecto.Changeset.change(account, totp_last_used_at: ~U[2000-01-01 00:00:00Z]))
    conn = post(conn, ~p"/login", login: %{email: account.email, password: password()})
    {recycle(post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)})), account}
  end

  test "token saved and never shown, the wait checked, extensions switched; the API", %{
    conn: conn
  } do
    t = tenant_fixture()
    {conn, admin} = signed_in(conn, user_fixture(t, "tenant_admin"))
    s = Core.scope_for(admin)
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "Dana"}, @actor)

    {:ok, view, html} = live(conn, ~p"/app/mobile-push")
    assert html =~ "Push is off on this server"
    {:ok, _} = Core.update_platform_settings(%{push_provider: "gateway"}, @actor)
    {:ok, view, html} = live(conn, ~p"/app/mobile-push")
    refute html =~ "Push is off"
    assert html =~ t.sip_domain and html =~ "No token saved."

    view
    |> form("#push-form", push: %{push_token: "meow_pbx_abcdef123456", wait_seconds: "8"})
    |> render_submit()

    html = render(view)
    assert html =~ "Saved: meow_pbx…" and not (html =~ "abcdef123456")
    assert %{push_token: "meow_pbx_abcdef123456", wait_seconds: 8} = Core.push_settings(s)

    assert view |> form("#push-form", push: %{wait_seconds: "99"}) |> render_submit() =~
             "less than or equal to 30"

    view |> element("#push-ext-#{ext.id} input") |> render_click()
    assert Core.get_extension!(s, ext.id).push_wake

    {:ok, _, token} = Core.create_api_key(s, %{name: "k", scopes: ~w(read write)}, @actor)
    api = fn -> build_conn() |> put_req_header("authorization", "Bearer " <> token) end

    assert %{
             "data" => %{
               "token_prefix" => "meow_pbx",
               "token_usable" => true,
               "wait_seconds" => 8
             }
           } =
             api.() |> get("/v1/push-settings") |> json_response(200)

    assert %{"data" => %{"token_prefix" => nil}} =
             api.() |> patch("/v1/push-settings", %{push_token: nil}) |> json_response(200)

    assert api.() |> post("/v1/push-settings/check") |> json_response(400)
  end
end
