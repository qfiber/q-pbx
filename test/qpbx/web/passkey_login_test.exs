defmodule QPBX.Web.PasskeyLoginTest do
  @moduledoc "Passkeys at sign-in: set up as the first second factor, then signing in with one."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core
  import Ecto.Query
  alias QPBX.FakeAuthenticator, as: Fake
  alias QPBX.Repo

  # The options the page gave the browser (the button's data-passkey-options).
  defp page_options(html, mode) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("#passkey-#{mode}")
    |> LazyHTML.attribute("data-passkey-options")
    |> hd()
    |> Jason.decode!(keys: :atoms)
  end

  defp password_step(conn, account) do
    conn = post(conn, ~p"/login", login: %{email: account.email, password: password()})
    recycle(conn)
  end

  test "a tenant admin sets up a passkey instead of the app, saves the codes, signs in with it",
       %{conn: conn} do
    admin = user_fixture(tenant_fixture(), "tenant_admin")
    fake = Fake.new()

    conn = conn |> password_step(admin) |> get(~p"/2fa/setup")
    html = html_response(conn, 200)

    conn =
      post(recycle(conn), ~p"/2fa/setup/passkey",
        passkey: Fake.create(fake, page_options(html, "create"))
      )

    assert html_response(conn, 200) =~ "recovery-form"
    conn = post(recycle(conn), ~p"/2fa/recovery", recovery: %{saved: "true"})
    assert redirected_to(conn) == ~p"/app"
    refute Core.totp_enabled?(admin)
    assert [%{name: "Test key"}] = Core.list_passkeys(admin)

    # Next time: the password, then the passkey (no code field needed).
    conn = build_conn() |> password_step(admin) |> get(~p"/2fa")
    html = html_response(conn, 200)
    assert html =~ "Use a passkey"

    conn =
      post(recycle(conn), ~p"/2fa/passkey", passkey: Fake.get(fake, page_options(html, "get"), 1))

    assert redirected_to(conn) == ~p"/app"

    assert Repo.exists?(
             from a in Core.AuditLog,
               where:
                 a.action == "account.login" and fragment("?->>'method'", a.changes) == "passkey"
           )
  end

  test "a wrong signature is a wrong code; the answer is good once; no enrolling over a passkey",
       %{conn: conn} do
    admin = platform_admin_fixture()
    fake = Fake.new()
    {challenge, opts} = Core.passkey_registration(admin)
    {:ok, _, _} = Core.enrol_passkey(admin, challenge, Fake.create(fake, opts))

    conn = post(conn, ~p"/platform/login", login: %{email: admin.email, password: password()})
    assert redirected_to(conn) == ~p"/2fa"
    conn = get(recycle(conn), ~p"/2fa")
    html = html_response(conn, 200)
    answer = Fake.get(fake, page_options(html, "get"), 1, key: Fake.new().key)
    conn = post(recycle(conn), ~p"/2fa/passkey", passkey: answer)
    assert html_response(conn, 200) =~ "The passkey was not accepted."

    assert Repo.exists?(
             from a in Core.AuditLog,
               where: a.action == "account.login_failed" and a.target_id == ^admin.id
           )

    # A good answer to the old challenge: refused (each page's challenge is used once).
    old = Fake.get(fake, page_options(html, "get"), 2)
    conn = post(recycle(conn), ~p"/2fa/passkey", passkey: old)
    assert html_response(conn, 200) =~ "The passkey was not accepted."

    # The password alone does not let someone add their own passkey.
    assert get(recycle(conn), ~p"/2fa/setup") |> redirected_to() == ~p"/2fa"
    conn = post(recycle(conn), ~p"/2fa/setup/passkey", passkey: %{})
    assert redirected_to(conn) == ~p"/2fa"
    assert [_] = Core.list_passkeys(admin)
  end

  test "My account: add a passkey after the password, remove it", %{conn: conn} do
    {conn, user} = signed_in(conn, user_fixture(tenant_fixture(), "tenant_user"))
    {:ok, _, [c1, c2 | _]} = Core.first_recovery_codes(user)
    {:ok, view, _} = live(conn, ~p"/app/account")

    html = view |> element("#add-passkey-button") |> render_click()
    params = Fake.create(Fake.new(), page_options(html, "create")) |> Map.put("name", "Laptop")

    html =
      view
      |> form("#add-passkey-form",
        check: %{name: "Laptop", current_password: password(), current_code: c1}
      )
      |> render_submit(%{check: Map.take(params, ["attestation", "client_data"])})

    assert html =~ "Laptop"
    assert [%{id: id, name: "Laptop"}] = Core.list_passkeys(user)

    view |> element("#passkey-#{id} button", "Remove") |> render_click()

    html =
      view
      |> form("#remove-passkey-form", check: %{current_password: password(), current_code: c2})
      |> render_submit()

    assert html =~ "Passkey removed."
    assert Core.list_passkeys(user) == []
  end
end
