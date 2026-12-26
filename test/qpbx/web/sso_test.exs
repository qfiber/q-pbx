defmodule QPBX.Web.SsoTest do
  @moduledoc "Single sign-on (#92) against a fake OpenID Connect provider over real HTTPS."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, HttpsReceiver, Repo}
  alias QPBX.Core.{AuditLog, User}

  @portal "portal.example.test"

  setup do
    key = :public_key.generate_key({:rsa, 2048, 65_537})
    {:ok, idp} = Agent.start_link(fn -> %{key: key, claims: %{}, discovery: %{}, info: nil} end)
    url = HttpsReceiver.start(fn conn, body -> answer(idp, conn, body) end)
    Agent.update(idp, &Map.put(&1, :url, url))

    tenant = tenant_fixture()
    admin = user_fixture(tenant, "tenant_admin")
    %{idp: idp, url: url, tenant: tenant, admin: admin, scope: Core.scope_for(admin)}
  end

  defp answer(idp, conn, body) do
    s = Agent.get(idp, & &1)

    case conn.request_path do
      "/.well-known/openid-configuration" ->
        doc = %{
          issuer: s.url,
          authorization_endpoint: s.url <> "/authorize",
          token_endpoint: s.url <> "/token",
          jwks_uri: s.url <> "/keys",
          userinfo_endpoint: s.url <> "/userinfo"
        }

        {200, Jason.encode!(Map.merge(doc, s.discovery))}

      "/keys" ->
        jwk = %{kty: "RSA", kid: "k1", use: "sig", n: b64(elem(s.key, 2)), e: b64(65_537)}
        {200, Jason.encode!(%{keys: [Map.get(s, :jwk, jwk)]})}

      "/token" ->
        Agent.update(
          idp,
          &Map.merge(&1, %{form: URI.decode_query(body), headers: conn.req_headers})
        )

        {200, Jason.encode!(%{id_token: Map.get(s, :id_token) || jwt(s), access_token: "at"})}

      "/userinfo" ->
        if s.info, do: {200, Jason.encode!(s.info)}, else: {403, "{}"}

      _ ->
        {404, "Not Found"}
    end
  end

  defp b64(n) when is_integer(n), do: n |> :binary.encode_unsigned() |> b64()
  defp b64(b), do: Base.url_encode64(b, padding: false)

  defp jwt(s) do
    head = b64(Jason.encode!(%{alg: Map.get(s, :alg, "RS256"), kid: "k1"}))
    data = head <> "." <> b64(Jason.encode!(s.claims))
    data <> "." <> b64(:public_key.sign(data, :sha256, Map.get(s, :sign_with, s.key)))
  end

  defp set_up(c, attrs \\ %{}) do
    attrs =
      Map.merge(
        %{issuer: c.url, client_id: "cid", client_secret: "s3cret", email_domains: "acme.test"},
        attrs
      )

    {:ok, found} = QPBX.Integrations.oidc_discover(c.url)
    cs = c.scope |> Core.sso_settings() |> Core.change_sso(attrs)
    {:ok, s} = Core.put_sso(c.scope, cs, found, c.admin)
    s
  end

  # The whole way: our redirect, the provider's answer, back to us.
  defp sign_in(c, claims, opts \\ []) do
    conn = get(%{build_conn() | host: @portal}, ~p"/sso/#{c.tenant.slug}")
    query = conn |> redirected_to() |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

    defaults = %{
      iss: c.url,
      aud: "cid",
      sub: "s-1",
      nonce: query["nonce"],
      exp: System.os_time(:second) + 300
    }

    Agent.update(c.idp, &Map.merge(&1, Map.new([{:claims, Map.merge(defaults, claims)} | opts])))

    conn =
      get(
        recycle(conn) |> Map.put(:host, @portal),
        ~p"/sso/callback?#{%{code: "c", state: query["state"]}}"
      )

    {conn, query}
  end

  defp refused?({conn, _}),
    do: redirected_to(conn) == "/login" and get_session(conn, :session_token) == nil

  defp reason do
    Repo.one(
      from a in AuditLog,
        where: a.action == "account.sso_failed",
        order_by: [desc: a.inserted_at, desc: a.id],
        limit: 1,
        select: a.changes["reason"]
    )
  end

  test "a new person gets an account and is signed in, past our second factor", c do
    set_up(c)
    {conn, query} = sign_in(c, %{email: "Dana@acme.test", name: "Dana"})

    assert redirected_to(conn) == "/app" and get_session(conn, :session_token)
    assert %User{tenant_id: tid, name: "Dana", hashed_password: nil} = user("dana@acme.test")
    assert tid == c.tenant.id

    # PKCE, and the secret in the header only.
    %{form: form, headers: headers} = Agent.get(c.idp, & &1)
    challenge = Base.url_encode64(:crypto.hash(:sha256, form["code_verifier"]), padding: false)
    assert query["code_challenge"] == challenge and query["scope"] == "openid email profile"
    assert form["redirect_uri"] == "https://#{@portal}/sso/callback"
    refute form["client_secret"]
    assert {"authorization", "Basic " <> Base.encode64("cid:s3cret")} in headers

    # The browser remembers its company on the shared login page.
    page = conn |> recycle() |> Map.put(:host, @portal) |> delete(~p"/logout")
    page = page |> recycle() |> Map.put(:host, @portal) |> get(~p"/login")
    assert html_response(page, 200) =~ ~s(href="/sso/#{c.tenant.slug}")

    # The second time by who they are, whatever their email is now.
    {conn, _} = sign_in(c, %{email: "dana.new@acme.test"})
    assert redirected_to(conn) == "/app"
    refute user("dana.new@acme.test")
  end

  test "an answer that is not proven is refused", c do
    set_up(c)
    other = :public_key.generate_key({:rsa, 2048, 65_537})
    email = %{email: "a@acme.test"}

    assert refused?(sign_in(c, email, sign_with: other)) and reason() == "bad_signature"
    assert refused?(sign_in(c, email, alg: "none", sign_with: c.idp |> Agent.get(& &1.key)))
    Agent.update(c.idp, &Map.drop(&1, [:alg, :sign_with]))
    assert refused?(sign_in(c, Map.put(email, :iss, "https://evil.test")))
    assert reason() == "wrong_issuer"
    assert refused?(sign_in(c, Map.put(email, :aud, "another")))
    assert refused?(sign_in(c, Map.put(email, :aud, ["cid", "another"])))
    assert refused?(sign_in(c, Map.put(email, :nonce, "old"))) and reason() == "wrong_nonce"
    assert refused?(sign_in(c, Map.put(email, :exp, System.os_time(:second) - 120)))
    refute user("a@acme.test")

    # Another browser's answer: no state of ours.
    conn = get(%{build_conn() | host: @portal}, ~p"/sso/callback?code=c&state=x")
    assert redirected_to(conn) == "/login"
  end

  test "only the company's domains, verified, and never another company's account", c do
    set_up(c)
    assert refused?(sign_in(c, %{email: "a@other.test"})) and reason() == "email_domain"
    assert refused?(sign_in(c, %{email: "a@acme.test", email_verified: false}))
    # A sign-in name people may choose themselves is no email.
    assert refused?(sign_in(c, %{preferred_username: "a@acme.test"}))
    assert reason() == "email_missing"

    other = user_fixture(tenant_fixture(), "tenant_admin", %{email: "boss@acme.test"})
    assert refused?(sign_in(c, %{email: other.email})) and reason() == "other_account"

    # An email given to another person at the provider does not open the first one's account.
    {conn, _} = sign_in(c, %{email: "a@acme.test"})
    assert redirected_to(conn) == "/app"
    assert refused?(sign_in(c, %{email: "a@acme.test", sub: "s-2"}))

    {:ok, tenant} =
      Core.update_tenant(c.tenant, %{limit_overrides: %{"max_users" => 1}}, {:system, "test"})

    assert refused?(sign_in(c, %{email: "new@acme.test", sub: "s-3"})) and
             reason() == "user_limit"

    {:ok, _} = Core.suspend(tenant, {:system, "test"})
    assert refused?(sign_in(c, %{email: "a@acme.test"})) and reason() == "suspended"
  end

  test "roles follow groups; the last admin stays", c do
    set_up(c, %{admin_groups: "CN=PBX,DC=acme\nroot", user_groups: "staff"})
    assert refused?(sign_in(c, %{email: "a@acme.test", groups: ["x"]})) and reason() == "no_group"

    sign_in(c, %{email: "a@acme.test", groups: ["CN=PBX,DC=acme"]})
    assert User.role(user("a@acme.test")) == "tenant_admin"
    sign_in(c, %{email: "a@acme.test", groups: ["staff"]})
    assert User.role(user("a@acme.test")) == "tenant_user"

    # Groups only at the userinfo endpoint (Okta), and only that same person's.
    sign_in(c, %{email: "a@acme.test"}, info: %{sub: "s-1", groups: ["root"]})
    assert User.role(user("a@acme.test")) == "tenant_admin"
    assert refused?(sign_in(c, %{email: "a@acme.test"}, info: %{sub: "s-9", groups: ["root"]}))

    claims = %{email: "a@acme.test", _claim_names: %{groups: "src1"}}
    assert refused?(sign_in(c, claims, info: nil)) and reason() == "too_many_groups"

    {:ok, _} = Core.delete_user(c.scope, user("a@acme.test").id, c.admin)
    Repo.update!(Ecto.Changeset.change(Repo.get!(User, c.admin.id), email: "last@acme.test"))
    {conn, _} = sign_in(c, %{email: "last@acme.test", groups: ["staff"]})
    assert redirected_to(conn) == "/app"
    assert User.role(user("last@acme.test")) == "tenant_admin"
  end

  test "required: users' passwords and setup links lead to it, admins keep theirs", c do
    set_up(c, %{required: true, create_users: false})
    user = user_fixture(c.tenant, "tenant_user", %{email: "u@acme.test"})

    login = fn a ->
      post(build_conn(), ~p"/login", login: %{email: a.email, password: password()})
    end

    assert html_response(login.(user), 200) =~ "signs in with single sign-on"
    assert redirected_to(login.(c.admin)) =~ "/2fa"

    token = Core.setup_token(user)
    to = ~p"/sso/#{c.tenant.slug}"
    assert build_conn() |> get(~p"/setup/#{token}") |> redirected_to() == to
    attrs = %{password: "a long new password", password_confirmation: "a long new password"}
    assert build_conn() |> put(~p"/setup/#{token}", account: attrs) |> redirected_to() == to

    # From another address: to the one registered at the provider.
    assert build_conn() |> get(to) |> redirected_to() == "https://#{@portal}" <> to

    assert refused?(sign_in(c, %{email: "new@acme.test"})) and reason() == "no_account"
    {conn, _} = sign_in(c, %{email: "u@acme.test"})
    assert redirected_to(conn) == "/app"
  end

  test "Google: a personal account with a work address is not the company's", c do
    s = %{set_up(c) | issuer: "https://accounts.google.com"}
    claims = %{"sub" => "g", "email" => "a@acme.test", "email_verified" => true}
    assert Core.sso_sign_in(s, claims) == {:error, :email_domain}
    assert {:ok, _} = Core.sso_sign_in(s, Map.put(claims, "hd", "acme.test"))
  end

  test "ES256 keys", c do
    s = set_up(c)
    {public, private} = :crypto.generate_key(:ecdh, :secp256r1)
    <<4, x::binary-32, y::binary-32>> = public
    jwk = %{kty: "EC", crv: "P-256", x: b64(x), y: b64(y)}
    flow = QPBX.Integrations.oidc_flow()
    exp = System.os_time(:second) + 60
    body = %{iss: c.url, aud: "cid", sub: "e", nonce: flow.nonce, exp: exp, email: "e@acme.test"}
    data = b64(~s({"alg":"ES256"})) <> "." <> b64(Jason.encode!(body))
    der = :crypto.sign(:ecdsa, :sha256, data, [private, :secp256r1])
    {_, r, z} = :public_key.der_decode(:"ECDSA-Sig-Value", der)

    token = data <> "." <> b64(<<r::256, z::256>>)
    Agent.update(c.idp, &Map.merge(&1, %{jwk: jwk, id_token: token}))
    assert {:ok, %{"sub" => "e"}} = QPBX.Integrations.oidc_claims(s, "c", "https://x", flow)
  end

  test "the settings page: checks, saves, keeps the secret, turns off", c do
    {conn, _} = signed_in(build_conn(), c.admin)
    {:ok, view, html} = live(conn, ~p"/app/single-sign-on")
    assert html =~ "https://#{@portal}/sso/callback"

    save = fn attrs -> view |> form("#sso-form", sso: attrs) |> render_submit() end
    good = %{issuer: c.url, client_id: "cid", client_secret: "s3cret", email_domains: "acme.test"}

    assert save.(%{good | email_domains: ""}) =~ "add at least one"
    assert save.(%{good | issuer: "http://x"}) =~ "must be an https address"
    assert save.(%{good | issuer: c.url <> "/nothing"}) =~ "did not answer"
    Agent.update(c.idp, &Map.put(&1, :discovery, %{issuer: "https://other.test"}))
    assert save.(good) =~ "names itself differently"
    Agent.update(c.idp, &Map.put(&1, :discovery, %{}))

    html = save.(%{good | issuer: c.url <> "/.well-known/openid-configuration"})
    assert html =~ "/sso/#{c.tenant.slug}" and not (html =~ "s3cret")

    save.(%{good | client_secret: "", email_domains: "@Acme.test\nacme.example"})

    assert %{client_secret: "s3cret", email_domains: ["acme.test", "acme.example"]} =
             Core.sso_settings(c.scope)

    refute Repo.exists?(from a in AuditLog, where: fragment("?::text like '%s3cret%'", a.changes))

    # Another client: people are matched by their email again.
    sign_in(c, %{email: "a@acme.test"})
    assert user("a@acme.test").sso_subject
    save.(%{good | client_id: "cid2", client_secret: ""})
    refute user("a@acme.test").sso_subject

    view |> element("#remove-sso") |> render_click()
    refute Core.sso_of(c.tenant.slug)
  end

  test "a reseller's admin inside the company cannot set it", c do
    {_, admin} = reseller_admin_fixture()
    cs = Core.change_sso(Core.sso_settings(c.scope), %{})
    assert Core.put_sso(c.scope, cs, %{}, admin) == {:error, :not_allowed}
    assert Core.delete_sso(c.scope, admin) == {:error, :not_allowed}
  end

  defp user(email), do: Repo.preload(Repo.get_by(User, email: email), :user_role)
end
