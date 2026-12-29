defmodule QPBX.Web.CellLoginTest do
  @moduledoc "Signing in on the directory of several cells: the email, then the cell's own address."
  use QPBX.Web.ConnCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core.LoginGuard.Failure
  alias QPBX.{Directory, DirectoryNginx, Repo}

  @actor {:system, "t"}

  setup do
    DirectoryNginx.setup_directory()
    {:ok, a: cell("cell-a"), b: cell("cell-b", ":8443")}
  end

  defp cell(name, port \\ "") do
    attrs = %{name: name, address: "https://#{name}.example.test#{port}"}
    {:ok, cell, _} = Directory.invite_cell(attrs, @actor)
    joined = [joined_at: DateTime.utc_now(:second), removed_at: nil]
    cell |> Ecto.Changeset.change(joined) |> Repo.update!()
  end

  defp has(cell, kind, email) do
    entry = %{"kind" => kind, "value" => email, "organization" => nil}
    {:ok, %{taken: []}} = Directory.reserve_names(cell, [entry], 1)
  end

  defp ask(email), do: post(build_conn(), "/login", login: %{email: email})

  # Where the page leads: its one link out.
  defp target(conn) do
    [url] = conn |> html_response(200) |> LazyHTML.from_document() |> hrefs("#to-cell")
    url
  end

  defp hrefs(html, selector), do: html |> LazyHTML.query(selector) |> LazyHTML.attribute("href")

  defp cell_of(conn), do: conn |> target() |> URI.parse() |> Map.fetch!(:host)

  test "companies' page asks for the email only; the platform's and resellers' admins sign in here",
       %{
         conn: conn
       } do
    html = conn |> get(~p"/login") |> html_response(200)
    assert html =~ ~s(action="/login")
    assert html =~ ~s(name="login[email]")
    refute html =~ "password]"

    {reseller, reseller_admin} = reseller_admin_fixture()
    {:ok, _} = QPBX.Core.finish_reseller_onboarding(reseller, reseller_admin)

    for {area, admin} <- [{"/platform", platform_admin_fixture()}, {"/reseller", reseller_admin}] do
      assert build_conn() |> get(area <> "/login") |> html_response(200) =~ "login[password]"
      {conn, _} = signed_in(build_conn(), admin)
      assert conn |> get(area <> "/account") |> html_response(200)
      assert conn |> get(area) |> html_response(200)
    end
  end

  test "resellers' admins are told where one kept in a cell signs in, whatever they type" do
    page = fn -> build_conn() |> get("/reseller/login") |> html_response(200) end
    assert page.() =~ ~s(id="in-its-cell")

    refused =
      post(build_conn(), "/reseller/login", login: %{email: "x@example.com", password: "wrong"})

    assert html_response(refused, 200) =~ ~s(id="in-its-cell")
    refute build_conn() |> get("/platform/login") |> html_response(200) =~ "in-its-cell"
    DirectoryNginx.cell()
    refute page.() =~ "in-its-cell"
  end

  test "an email leads to its cell's own sign-in page, itself only in the fragment", %{a: a, b: b} do
    has(b, "user_email", "bob@example.com")
    has(a, "user_email", "ann+1@example.com")

    conn = ask(" Ann+1@Example.com ")
    assert target(conn) == "https://cell-a.example.test/login#email=Ann%2B1%40Example.com"
    assert get_resp_header(conn, "location") == []
    # Nowhere else on the page, nor in a header or cookie.
    assert conn.resp_body |> String.split(~r/ann(\+|%2B)1/i) |> length() == 2
    refute inspect(conn.resp_headers) =~ ~r/ann/i
    # The policy is the usual one: no cell is named in it.
    [policy] = get_resp_header(conn, "content-security-policy")
    assert policy == QPBX.Web.CSP.policy(:none)

    assert target(ask("bob@example.com")) ==
             "https://cell-b.example.test:8443/login#email=bob%40example.com"
  end

  test "on a reseller's address its brand, and the person sent on as ever", %{conn: conn, a: a} do
    {:ok, r} = QPBX.Core.create_reseller(%{name: "Acme", slug: "acme"}, @actor)
    {:ok, r} = QPBX.Core.update_reseller_brand(r, %{product_name: "Acme Voice"}, @actor)
    has(a, "user_email", "ann@example.com")
    host = QPBX.Core.reseller_default_address(r)

    for path <- ["/login", "/reseller/login"],
        do: assert(%{conn | host: host} |> get(path) |> html_response(200) =~ "Acme Voice")

    answer = post(%{conn | host: host}, "/login", login: %{email: "ann@example.com"})
    assert target(answer) =~ "https://cell-a.example.test/login#"
    assert html_response(answer, 200) =~ "Acme Voice"
  end

  test "an email nobody has gets the same page, and always the same cell", %{a: a} do
    emails = for n <- 1..40, do: "nobody#{n}@example.com"
    first = Map.new(emails, &{&1, cell_of(ask(&1))})

    assert first |> Map.values() |> Enum.uniq() |> Enum.sort() ==
             ~w(cell-a.example.test cell-b.example.test)

    for email <- emails, do: assert(cell_of(ask(String.upcase(email))) == first[email])

    # The same page as a known one's, but for the address.
    has(a, "user_email", "known@example.com")
    cell_a = Enum.find(emails, &(first[&1] == "cell-a.example.test"))
    page = fn email -> email |> ask() |> html_response(200) |> normal(email) end
    assert page.("known@example.com") == page.(cell_a)

    # A new cell moves only the emails that are now its own.
    cell("cell-c")

    moved = for e <- emails, new = cell_of(ask(e)), new != first[e], do: new
    assert Enum.uniq(moved) == ["cell-c.example.test"]
    assert length(moved) < 30
  end

  defp normal(html, email) do
    html
    |> String.replace(URI.encode(email, &URI.char_unreserved?/1), "EMAIL")
    |> String.replace(~r/csrf-token" content="[^"]+"/, "")
  end

  test "an email of a removed cell leads to another; a cell that never joined to nobody", %{a: a} do
    {:ok, _, _} = Directory.invite_cell(%{name: "new", address: "https://new.test"}, @actor)
    has(a, "user_email", "ann@example.com")
    {:ok, _} = Directory.remove_cell("cell-a", @actor)
    emails = ["ann@example.com" | for(n <- 1..20, do: "nobody#{n}@example.com")]
    for email <- emails, do: assert(cell_of(ask(email)) == "cell-b.example.test")

    {:ok, _} = Directory.remove_cell("cell-b", @actor)

    html = "ann@example.com" |> ask() |> html_response(200)
    assert html =~ "Signing in is not possible at the moment"
    refute html =~ "to-cell"
  end

  test "whatever is typed, the link leads to a cell" do
    for email <- [
          "",
          "@evil.test",
          "x@y.test\"><script>alert(1)</script>",
          "a@b.test#/../..//evil.test?x=1&y=%00",
          "nul\0@example.com",
          "https://evil.test/",
          "javascript:alert(1)",
          "ünï@例え.test"
        ] do
      conn = ask(email)
      uri = conn |> target() |> URI.parse()
      assert {uri.scheme, uri.path, uri.query, uri.userinfo} == {"https", "/login", nil, nil}
      assert uri.host in ~w(cell-a.example.test cell-b.example.test)
      assert URI.decode_query(uri.fragment) == %{"email" => email}
      refute conn.resp_body =~ "<script>alert"
    end

    long = String.duplicate("a", 300) <> "@example.com"

    for login <- [%{email: long}, %{email: %{x: "1"}}, %{email: ["a"]}, %{}, "x"] do
      html = build_conn() |> post("/login", login: login) |> html_response(200)
      assert html =~ "find-cell-form"
    end
  end

  test "asking signs nobody in and counts against nobody, also a local account" do
    user = user_fixture(DirectoryNginx.older(fn -> tenant_fixture() end), "tenant_user")
    login = %{email: user.email, password: password()}
    conn = post(build_conn(), ~p"/login", login: login)
    assert target(conn) =~ "example.test"
    refute get_session(conn, :pending)

    for _ <- 1..12, do: assert(ask(user.email).status == 200)
    assert Repo.all(Failure) == []
  end

  test "a blocked address is blocked here too, and the human check is asked for" do
    from = fn ip -> %{build_conn() | remote_ip: ip} end
    blocked = {198, 51, 100, 131}
    for _ <- 1..5, do: from.(blocked) |> get("/setup/bogus-token")
    assert (from.(blocked) |> get(~p"/login")).status == 429
    assert (from.(blocked) |> post(~p"/login", login: %{email: "a@b.test"})).status == 429

    old = Application.get_env(:qpbx, QPBX.Web.Captcha)
    Application.put_env(:qpbx, QPBX.Web.Captcha, provider: :pow)
    on_exit(fn -> Application.put_env(:qpbx, QPBX.Web.Captcha, old) end)
    assert build_conn() |> get(~p"/login") |> html_response(200) =~ "data-pow-challenge"
    html = "a@b.test" |> ask() |> html_response(200)
    assert html =~ "automatic check did not pass"
    refute html =~ "to-cell"
  end

  test "a human check that did not pass is not counted" do
    old = Application.get_env(:qpbx, QPBX.Web.Captcha)
    Application.put_env(:qpbx, QPBX.Web.Captcha, provider: :pow)
    on_exit(fn -> Application.put_env(:qpbx, QPBX.Web.Captcha, old) end)

    for _ <- 1..7 do
      html = "a@b.test" |> ask() |> html_response(200)
      assert html =~ "automatic check did not pass"
      # Firefox would fill a used answer in again.
      assert html =~ ~r/<input[^>]+name="pow"[^>]+autocomplete="off"/
    end

    assert Repo.all(Failure) == []
    # The platform's own sign-in counts, as before.
    post(build_conn(), ~p"/platform/login", login: %{email: "a@b.test", password: "x"})
    assert [_] = Repo.all(Failure)
  end

  test "a platform admin finds their own page, and their email is as unknown as any", %{a: a} do
    admin = platform_admin_fixture()
    {conn, _} = signed_in(build_conn(), admin)
    out = delete(conn, ~p"/logout")
    assert redirected_to(out) == ~p"/platform/login"
    html = out |> recycle() |> get(~p"/platform/login") |> html_response(200)
    assert html |> LazyHTML.from_document() |> hrefs("#home-logo") == ["/platform/login"]

    html = build_conn() |> get(~p"/login") |> html_response(200) |> LazyHTML.from_document()
    assert hrefs(html, "#platform-login") == ["/platform/login"]
    assert hrefs(html, "#home-logo") == ["/login"]

    has(a, "user_email", "known@example.com")
    page = fn email -> email |> ask() |> html_response(200) |> normal(email) end
    host = cell_of(ask(admin.email))
    other = Enum.find(1..100, &(cell_of(ask("nobody#{&1}@example.com")) == host))
    assert page.(admin.email) == page.("nobody#{other}@example.com")
  end

  test "the platform's page is not named to an address it is closed to" do
    entry = %{level: "platform", kind: "allow", scope: "admin", cidr: "127.0.0.1", reason: "t"}
    {:ok, _} = QPBX.Firewall.create_entry(entry, @actor)
    assert build_conn() |> get(~p"/login") |> html_response(200) =~ "platform-login"
    conn = %{build_conn() | remote_ip: {198, 51, 100, 9}}
    refute conn |> get(~p"/login") |> html_response(200) =~ "platform-login"
  end

  describe "on a cell of a directory" do
    setup do
      Application.put_env(:qpbx, Directory, [])

      Repo.insert!(%Directory.Membership{
        id: true,
        address: "https://directory.example.test",
        private_key: "k",
        certificate: "c",
        authority: "a"
      })

      :persistent_term.put({Directory.Reservations, :member}, true)
      :ok
    end

    defp on_directory(conn, path) do
      html = conn |> get(path) |> html_response(200)
      assert html =~ "login[password]"
      html |> LazyHTML.from_document() |> hrefs("#on-directory")
    end

    test "its shared pages lead to the directory's: another email, or where admins open the cell" do
      for {path, to} <- [
            {"/login", "/login"},
            {"/reseller/login", "/reseller"},
            {"/platform/login", "/platform/cells"}
          ],
          do: assert(on_directory(build_conn(), path) == ["https://directory.example.test" <> to])

      # Also after a wrong password.
      login = %{email: "ann@example.com", password: "wrong"}
      html = build_conn() |> post(~p"/login", login: login) |> html_response(200)
      assert html =~ "on-directory"
    end

    test "not a company's or reseller's own address, nor an installation in no directory" do
      # The organizations are made before the cell joins: the directory's address answers nobody.
      :persistent_term.put({Directory.Reservations, :member}, false)
      tenant = tenant_fixture()
      {reseller, _} = reseller_admin_fixture()
      :persistent_term.put({Directory.Reservations, :member}, true)
      own = QPBX.Core.Brand.default_address(reseller)

      for {host, path} <- [
            {tenant.sip_domain, "/login"},
            {own, "/login"},
            {own, "/reseller/login"}
          ],
          do: assert(on_directory(%{build_conn() | host: host}, path) == [])

      :persistent_term.put({Directory.Reservations, :member}, false)
      assert on_directory(build_conn(), "/login") == []
    end
  end

  test "pages that need an account lead to the email page", %{conn: conn} do
    for {path, to} <- [
          {"/", "/login"},
          {"/app", "/login"},
          {"/app/users", "/login"},
          {"/2fa", "/login"},
          {"/2fa/setup", "/login"},
          {"/setup/x", "/login"},
          {"/sso/nobody", "/login"},
          {"/sso/callback", "/login"},
          {"/reseller", "/reseller/login"}
        ],
        do: assert(conn |> get(path) |> redirected_to() == to, path)
  end

  test "an installation that is no directory signs in as ever", %{conn: conn} do
    Application.put_env(:qpbx, Directory, [])
    assert conn |> get(~p"/login") |> html_response(200) =~ "login[password]"
    assert conn |> get(~p"/reseller/login") |> html_response(200) =~ "login[password]"
    user = user_fixture(tenant_fixture(), "tenant_user")
    login = %{email: user.email, password: password()}
    assert conn |> post(~p"/login", login: login) |> redirected_to() == ~p"/2fa/setup"
    assert_raise Phoenix.ActionClauseError, fn -> ask("a@b.test") end
  end
end
