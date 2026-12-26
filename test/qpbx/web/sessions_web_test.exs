defmodule QPBX.Web.SessionsWebTest do
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  # Signed in with the password and a code; again for the same `{user, secret}` as if 30 seconds
  # later (a code is taken once).
  defp log_in(conn, {user, secret} \\ totp_enabled(user_fixture(tenant_fixture(), "tenant_user"))) do
    QPBX.Repo.update!(
      Ecto.Changeset.change(Core.get_user(user.id), totp_last_used_at: ~U[2000-01-01 00:00:00Z])
    )

    conn = post(conn, ~p"/login", login: %{email: user.email, password: password()})
    conn = post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)})
    assert redirected_to(conn) == ~p"/app"
    {recycle(conn), user}
  end

  test "the cookie holds only a session token, and logout ends the session", %{conn: conn} do
    {conn, user} = log_in(conn)
    session = get_session(get(conn, ~p"/app"))
    assert is_binary(session["session_token"])
    refute Map.has_key?(session, "account")
    assert [_] = Core.list_sessions(user)

    conn = delete(conn, ~p"/logout")
    assert Core.list_sessions(user) == []
    assert get(recycle(conn), ~p"/app") |> redirected_to() == ~p"/login"
  end

  test "each kind of account goes back to its own sign-in page" do
    {_, reseller_admin} = reseller_admin_fixture()

    for {account, page} <- [
          {platform_admin_fixture(), "/platform/login"},
          {reseller_admin, "/reseller/login"},
          {user_fixture(tenant_fixture(), "tenant_user"), "/login"}
        ] do
      {conn, _} = signed_in(build_conn(), account)
      assert conn |> delete(~p"/logout") |> redirected_to() == page

      # The second step, once it took too long.
      late = {kind(account), account.id, System.os_time(:second) - 1000}
      conn = Plug.Test.init_test_session(build_conn(), pending: late)
      assert conn |> get(~p"/2fa") |> redirected_to() == page
    end

    assert build_conn() |> delete(~p"/logout") |> redirected_to() == ~p"/login"
    assert build_conn() |> get(~p"/2fa") |> redirected_to() == ~p"/login"
  end

  defp kind(%Core.PlatformAdmin{}), do: "platform_admin"
  defp kind(%Core.ResellerAdmin{}), do: "reseller_admin"
  defp kind(%Core.User{}), do: "user"

  test "a revoked session loses access on its next request", %{conn: conn} do
    {conn, user} = log_in(conn)
    assert get(conn, ~p"/app").status == 200
    {:ok, 1} = Core.revoke_sessions(user, {:system, "test"})
    assert get(conn, ~p"/app") |> redirected_to() == ~p"/login"
  end

  # The socket-level disconnect itself is Phoenix's (checked in the lab with a real browser);
  # here: revocation broadcasts "disconnect" on the session's live socket topic.
  test "revoking a session tells its open live pages to disconnect", %{conn: conn} do
    {_conn, user} = log_in(conn)
    [session] = Core.list_sessions(user)
    QPBX.Web.Endpoint.subscribe(QPBX.Web.Auth.socket_id(session.id))
    {:ok, 1} = Core.revoke_sessions(user, {:system, "test"})
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 2000
  end

  test "an action on a live page after revocation sends the user to log in", %{conn: conn} do
    {conn, user} = log_in(conn)
    {:ok, view, _} = live(conn, ~p"/app/account")
    # Revoke without the broadcast reaching this page (as from the CLI on another node).
    QPBX.Repo.delete_all(QPBX.Core.UserSession)

    assert {:error, {:redirect, %{to: "/login"}}} =
             view |> element("#revoke-others") |> render_click()

    _ = user
  end

  test "the account page lists sessions and signs out the others", %{conn: conn} do
    {user, _} = pair = totp_enabled(user_fixture(tenant_fixture(), "tenant_user"))
    {conn, _} = log_in(conn, pair)
    {other_conn, _} = log_in(build_conn(), pair)
    {:ok, view, html} = live(conn, ~p"/app/account")
    assert html =~ "This browser"
    assert length(Core.list_sessions(user)) == 2

    view |> element("#revoke-others") |> render_click()
    assert [_] = Core.list_sessions(user)
    assert get(other_conn, ~p"/app") |> redirected_to() == ~p"/login"
  end
end
