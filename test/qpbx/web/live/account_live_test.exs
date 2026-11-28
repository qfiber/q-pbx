defmodule QPBX.Web.AccountLiveTest do
  @moduledoc "My account: profile, password, 2FA with recovery codes; recovery codes at sign-in."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  defp signed_in(conn, account) do
    conn = post(conn, ~p"/login", login: %{email: account.email, password: password()})
    recycle(post(recycle(conn), ~p"/2fa/skip"))
  end

  setup %{conn: conn} do
    user = user_fixture(tenant_fixture(), "tenant_user")
    %{conn: signed_in(conn, user), user: user}
  end

  test "profile and password", %{conn: conn, user: user} do
    {:ok, view, html} = live(conn, ~p"/app/account")
    assert html =~ "My account" and html =~ user.email

    view |> form("#profile-form", profile: %{name: "Noa Levi", locale: "en"}) |> render_submit()
    assert Core.get_user(user.id).name == "Noa Levi"

    assert {:error, {:redirect, %{to: "/locale/ar"}}} =
             view
             |> form("#profile-form", profile: %{name: "Noa", locale: "ar"})
             |> render_submit()

    {:ok, view, _} = live(conn, ~p"/app/account")

    html =
      view
      |> form("#password-form",
        password: %{
          current_password: "wrong",
          password: "x" <> password(),
          password_confirmation: "x" <> password()
        }
      )
      |> render_submit()

    assert html =~ "is not correct"

    html =
      view
      |> form("#password-form",
        password: %{
          current_password: password(),
          password: "x" <> password(),
          password_confirmation: "x" <> password()
        }
      )
      |> render_submit()

    assert html =~ "Password changed."
    assert {:ok, _} = Core.authenticate_user(user.email, "x" <> password())
  end

  test "turn 2FA on: the codes shown once; sign in later with one of them", %{
    conn: conn,
    user: user
  } do
    {:ok, view, _} = live(conn, ~p"/app/account")
    html = view |> element("#start-totp") |> render_click()

    [secret32] =
      Regex.run(~r{id="totp-secret"[^>]*>\s*([A-Z2-7]+)}, html, capture: :all_but_first)

    secret = Base.decode32!(secret32, padding: false)

    assert view
           |> form("#totp-form", check: %{current_password: "wrong", code: totp_code(secret)})
           |> render_submit() =~ "is not correct"

    html =
      view
      |> form("#totp-form", check: %{current_password: password(), code: totp_code(secret)})
      |> render_submit()

    codes = Regex.scan(~r|<li>([a-z2-9]{5}-[a-z2-9]{5})</li>|, html, capture: :all_but_first)
    assert length(codes) == 10
    assert html =~ "10 codes left"

    # Later, without the phone.
    conn = post(build_conn(), ~p"/login", login: %{email: user.email, password: password()})
    assert redirected_to(conn) == ~p"/2fa"
    [[code] | _] = codes
    conn = post(recycle(conn), ~p"/2fa", totp: %{code: code})
    assert redirected_to(conn) == ~p"/app"
    assert Core.recovery_codes_left(Core.get_user(user.id)) == 9
  end

  test "2FA set up before recovery codes existed: a warning to make some", %{
    conn: conn,
    user: user
  } do
    secret = Core.new_totp_secret()
    {:ok, _} = Core.enable_totp(user, secret, totp_code(secret))
    conn = post(build_conn(), ~p"/login", login: %{email: user.email, password: password()})

    QPBX.Repo.update!(
      Ecto.Changeset.change(Core.get_user(user.id), totp_last_used_at: ~U[2000-01-01 00:00:00Z])
    )

    conn = recycle(post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)}))
    {:ok, view, html} = live(conn, ~p"/app/account")
    assert html =~ ~s(id="no-codes")

    view |> element("#new-codes-button") |> render_click()
    html = view |> form("#check-form", check: %{current_password: password()}) |> render_submit()
    refute html =~ ~s(id="no-codes")
    assert html =~ "10 codes left"

    # A tenant user may turn it off, after the password.
    view |> element("#disable-totp-button") |> render_click()

    html =
      view |> form("#disable-form", check: %{current_password: password()}) |> render_submit()

    assert html =~ "Two-factor authentication is off."
    refute Core.totp_enabled?(Core.get_user(user.id))
  end
end
