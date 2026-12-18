defmodule QPBX.Web.LoginProtectionTest do
  use QPBX.Web.ConnCase, async: false
  import QPBX.Fixtures
  import Ecto.Query, except: [from: 2]
  alias QPBX.Repo

  defp from(conn, ip), do: %{conn | remote_ip: ip}

  defp attempt(ip, email, password) do
    build_conn() |> from(ip) |> post(~p"/login", login: %{email: email, password: password})
  end

  test "5 failed logins from one IP block it (HTTP 429), even with the right password next" do
    user = user_fixture(tenant_fixture(), "tenant_user")
    ip = {198, 51, 100, 21}

    for _ <- 1..4,
        do:
          assert(
            html_response(attempt(ip, user.email, "wrong password!!"), 200) =~
              "Wrong email or password"
          )

    assert html_response(attempt(ip, user.email, "wrong password!!"), 429) =~
             "Too many failed attempts"

    assert attempt(ip, user.email, password()).status == 429
    assert build_conn() |> from(ip) |> get(~p"/login") |> Map.get(:status) == 429

    # Another IP, same account: the account itself is never locked.
    assert redirected_to(attempt({198, 51, 100, 22}, user.email, password())) == ~p"/2fa/setup"
  end

  test "wrong 2FA codes count too" do
    {:ok, user} =
      QPBX.Core.create_user(
        tenant_fixture(),
        %{email: "c@x.test", name: "C"},
        "tenant_user",
        {:system, "t"}
      )

    {:ok, user} =
      QPBX.Core.complete_setup(user, %{password: password(), password_confirmation: password()})

    secret = QPBX.Core.new_totp_secret()
    {:ok, _} = QPBX.Core.enable_totp(user, secret, totp_code(secret))
    ip = {198, 51, 100, 23}
    conn = attempt(ip, user.email, password())
    assert redirected_to(conn) == ~p"/2fa"

    conn =
      Enum.reduce(1..4, recycle(conn), fn _, c ->
        c |> from(ip) |> post(~p"/2fa", totp: %{code: "000000"}) |> recycle()
      end)

    assert conn |> from(ip) |> post(~p"/2fa", totp: %{code: "000000"}) |> Map.get(:status) == 429
  end

  test "10 wrong 2FA codes on one account end the pending login, from any address" do
    {user, _secret} = totp_enabled(user_fixture(tenant_fixture(), "tenant_user"))
    conn = attempt({198, 51, 100, 40}, user.email, password())
    assert redirected_to(conn) == ~p"/2fa"

    # Each code from another address, so no address reaches its own limit.
    conn =
      Enum.reduce(1..9, recycle(conn), fn n, c ->
        c = c |> from({198, 51, 100, 40 + n}) |> post(~p"/2fa", totp: %{code: "000000"})
        assert html_response(c, 200) =~ "not valid"
        recycle(c)
      end)

    conn = conn |> from({198, 51, 100, 50}) |> post(~p"/2fa", totp: %{code: "000000"})
    assert redirected_to(conn) == ~p"/login"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Too many wrong codes"

    # The password again: the 2FA step stays closed.
    conn = attempt({198, 51, 100, 51}, user.email, password())
    conn = conn |> recycle() |> from({198, 51, 100, 51}) |> get(~p"/2fa")
    assert redirected_to(conn) == ~p"/login"
  end

  test "sign-ins and failed attempts are audited, without what was typed" do
    {user, secret} = totp_enabled(user_fixture(tenant_fixture(), "tenant_user"))
    ip = {198, 51, 100, 60}
    attempt(ip, user.email, "wrong password!!")
    attempt(ip, "nobody@example.com", "wrong password!!")
    conn = attempt(ip, user.email, password())
    conn |> recycle() |> from(ip) |> post(~p"/2fa", totp: %{code: "000000"})

    conn
    |> recycle()
    |> from(ip)
    |> put_req_header("user-agent", "TestBrowser/1")
    |> post(~p"/2fa", totp: %{code: totp_code(secret)})

    entries = fn action ->
      QPBX.Core.AuditLog |> where([a], a.action == ^action) |> Repo.all()
    end

    failed =
      entries.("account.login_failed")
      |> Enum.filter(&(&1.changes["ip"] == "198.51.100.60"))
      |> Enum.map(&{&1.target_id, &1.changes["kind"]})
      |> Enum.sort()

    assert failed == Enum.sort([{user.id, "password"}, {nil, "password"}, {user.id, "totp"}])

    refute Enum.any?(
             entries.("account.login_failed"),
             &(&1.changes |> Map.values() |> Enum.member?("wrong password!!"))
           )

    assert [%{changes: changes}] =
             Enum.filter(entries.("account.login"), &(&1.target_id == user.id))

    assert changes["method"] == "totp"
    assert changes["ip"] == "198.51.100.60"
    assert changes["user_agent"] == "TestBrowser/1"
  end

  test "a wrong password on /login with a platform admin's email does not count against the admin" do
    admin = platform_admin_fixture()
    attempt({198, 51, 100, 70}, admin.email, "wrong password!!")

    refute Repo.get(QPBX.Core.LoginGuard.Failure, "account:PlatformAdmin:#{admin.id}")

    assert QPBX.Core.AuditLog
           |> where([a], a.action == "account.login_failed" and is_nil(a.target_id))
           |> Repo.exists?()
  end

  test "the session cookie is encrypted" do
    {conn, _} = signed_in(build_conn(), user_fixture(tenant_fixture(), "tenant_user"))
    cookie = Plug.Conn.fetch_cookies(conn).req_cookies["_qpbx_key"]
    # A signed-only cookie starts with the encoded "HS256" header and carries its contents in
    # plain base64; no part of an encrypted one decodes to them.
    refute String.starts_with?(cookie, "SFMyNTY")

    refute cookie
           |> String.split(".")
           |> Enum.any?(&(Base.url_decode64(&1, padding: false) |> inspect() =~ "session_token"))
  end

  test "bad setup links count as failures" do
    ip = {198, 51, 100, 24}
    for _ <- 1..4, do: build_conn() |> from(ip) |> get("/setup/bogus-token")
    assert build_conn() |> from(ip) |> get("/setup/bogus-token") |> Map.get(:status) == 429
  end

  defp allow(scope, cidr) do
    {:ok, _} =
      QPBX.Firewall.create_entry(
        %{level: "platform", kind: "allow", scope: scope, cidr: cidr, reason: "office"},
        {:system, "t"}
      )

    _ = QPBX.Firewall.sync_status()
  end

  test "IPs in a sign-in limits entry are never blocked" do
    allow("login", "198.51.100.0/28")
    user = user_fixture(tenant_fixture(), "tenant_user")
    ip = {198, 51, 100, 5}
    for _ <- 1..7, do: attempt(ip, user.email, "wrong password!!")
    assert redirected_to(attempt(ip, user.email, password())) == ~p"/2fa/setup"
  end

  test "from an address exempt from the limits, wrong 2FA codes still close the account's step" do
    allow("login", "198.51.100.64/28")
    {user, _secret} = totp_enabled(user_fixture(tenant_fixture(), "tenant_user"))
    ip = {198, 51, 100, 70}
    conn = attempt(ip, user.email, password())

    conn =
      Enum.reduce(1..10, recycle(conn), fn _, c ->
        c |> from(ip) |> post(~p"/2fa", totp: %{code: "000000"}) |> recycle()
      end)

    assert {:blocked, _} = QPBX.Core.login_totp_check(user)
    assert conn |> from(ip) |> get(~p"/2fa") |> redirected_to() == ~p"/login"
  end

  test "a right password alone does not clear the address's failures" do
    {user, _secret} = totp_enabled(user_fixture(tenant_fixture(), "tenant_user"))
    ip = {198, 51, 100, 90}
    for _ <- 1..4, do: attempt(ip, user.email, "wrong password!!")
    assert redirected_to(attempt(ip, user.email, password())) == ~p"/2fa"
    assert attempt(ip, user.email, "wrong password!!").status == 429
  end

  test "an All or HTTPS allow entry no longer skips the sign-in limits" do
    allow("all", "198.51.100.32/28")
    allow("https", "198.51.100.48/28")
    user = user_fixture(tenant_fixture(), "tenant_user")

    for ip <- [{198, 51, 100, 33}, {198, 51, 100, 49}] do
      for _ <- 1..4, do: attempt(ip, user.email, "wrong password!!")
      assert attempt(ip, user.email, "wrong password!!").status == 429
    end
  end

  describe "with the built-in proof of work" do
    setup do
      old = Application.get_env(:qpbx, QPBX.Web.Captcha)
      Application.put_env(:qpbx, QPBX.Web.Captcha, provider: :pow)
      on_exit(fn -> Application.put_env(:qpbx, QPBX.Web.Captcha, old) end)
    end

    test "the login form carries a challenge, and a login without the answer fails" do
      user = user_fixture(tenant_fixture(), "tenant_user")
      ip = {198, 51, 100, 30}
      html = build_conn() |> from(ip) |> get(~p"/login") |> html_response(200)
      assert html =~ "data-pow-challenge"

      assert html_response(attempt(ip, user.email, password()), 200) =~
               "automatic check did not pass"
    end

    test "an address in a sign-in limits entry still gets the check" do
      allow("login", "198.51.100.64/28")
      user = user_fixture(tenant_fixture(), "tenant_user")
      ip = {198, 51, 100, 65}

      assert build_conn() |> from(ip) |> get(~p"/login") |> html_response(200) =~
               "data-pow-challenge"

      assert html_response(attempt(ip, user.email, password()), 200) =~
               "automatic check did not pass"
    end

    test "a login with a solved challenge goes through" do
      user = user_fixture(tenant_fixture(), "tenant_user")
      ch = QPBX.Web.Captcha.Pow.challenge()

      n =
        Enum.find(
          0..ch.maxnumber,
          &(Base.encode16(:crypto.hash(:sha256, ch.salt <> Integer.to_string(&1)), case: :lower) ==
              ch.challenge)
        )

      pow =
        Base.encode64(
          Jason.encode!(%{
            algorithm: ch.algorithm,
            challenge: ch.challenge,
            number: n,
            salt: ch.salt,
            signature: ch.signature
          })
        )

      conn =
        build_conn()
        |> from({198, 51, 100, 31})
        |> post(~p"/login", login: %{email: user.email, password: password()}, pow: pow)

      assert redirected_to(conn) == ~p"/2fa/setup"
    end
  end
end
