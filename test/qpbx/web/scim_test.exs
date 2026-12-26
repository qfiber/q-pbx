defmodule QPBX.Web.ScimTest do
  @moduledoc "SCIM (#92, S-2): the requests Entra ID, Okta and Keycloak send."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Repo}
  alias QPBX.Core.{SsoSettings, User}

  setup do
    tenant = tenant_fixture()
    admin = user_fixture(tenant, "tenant_admin", %{email: "boss@#{tenant.slug}.test"})

    Repo.insert!(%SsoSettings{
      tenant_id: tenant.id,
      issuer: "https://idp.test",
      client_id: "c",
      client_secret: "s",
      provider: %{},
      email_domains: ["#{tenant.slug}.test"]
    })

    scope = Core.scope_for(admin)
    {:ok, token} = Core.new_scim_token(scope, admin)
    %{tenant: tenant, admin: admin, scope: scope, token: token, domain: tenant.slug <> ".test"}
  end

  defp scim(c, method, path, body \\ nil) do
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> c.token)
      |> put_req_header("content-type", "application/scim+json")
      |> dispatch(@endpoint, method, "/scim/v2" <> path, body && Jason.encode!(body))

    {conn.status, if(conn.resp_body == "", do: nil, else: Jason.decode!(conn.resp_body))}
  end

  # As Entra ID makes a person: the user name is not the email.
  defp dana(c, more \\ %{}) do
    Map.merge(
      %{
        schemas: ["urn:ietf:params:scim:schemas:core:2.0:User"],
        externalId: "ext-1",
        userName: "dana.upn@#{c.domain}",
        displayName: "Dana Levi",
        emails: [%{primary: true, type: "work", value: "dana@#{c.domain}"}],
        active: true
      },
      more
    )
  end

  defp find(c, filter), do: scim(c, :get, "/Users?" <> URI.encode_query(filter: filter))

  test "the token: needed, replaced, turned off, and the company suspended", c do
    assert {401, _} = scim(%{c | token: "scim_wrong"}, :get, "/Users")
    assert build_conn() |> get("/scim/v2/Users") |> Map.fetch!(:status) == 401
    assert {200, _} = scim(c, :get, "/ServiceProviderConfig")
    assert {404, _} = scim(c, :get, "/Nothing")

    {:ok, new} = Core.new_scim_token(c.scope, c.admin)
    assert {401, _} = scim(c, :get, "/Users")
    c = %{c | token: new}
    assert {200, _} = scim(c, :get, "/Users")

    {_, reseller} = reseller_admin_fixture()
    assert Core.new_scim_token(c.scope, reseller) == {:error, :not_allowed}

    {:ok, tenant} = Core.suspend(c.tenant, {:system, "test"})
    assert {403, _} = scim(c, :get, "/Users")
    {:ok, _} = Core.resume(tenant, {:system, "test"})
    {:ok, _} = Core.revoke_scim_token(c.scope, c.admin)
    assert {401, _} = scim(c, :get, "/Users")
  end

  test "no more people than the plan allows", c do
    {:ok, _} =
      Core.update_tenant(c.tenant, %{limit_overrides: %{"max_users" => 1}}, {:system, "t"})

    assert {403, %{"detail" => detail}} = scim(c, :post, "/Users", dana(c))
    assert detail =~ "no more users"
  end

  test "a person made, found, changed and removed", c do
    assert {200, %{"totalResults" => 0}} = find(c, ~s(userName eq "dana.upn@#{c.domain}"))
    assert {201, %{"id" => id} = made} = scim(c, :post, "/Users", dana(c))
    assert made["userName"] == "dana.upn@#{c.domain}" and made["active"]
    user = Core.get_user(id)
    assert user.email == "dana@#{c.domain}" and User.role(user) == "tenant_user"
    assert {409, %{"scimType" => "uniqueness"}} = scim(c, :post, "/Users", dana(c))

    for f <- [
          ~s(userName eq "DANA.upn@#{c.domain}"),
          ~s(externalId eq "ext-1"),
          ~s(emails.value eq "dana@#{c.domain}")
        ],
        do: assert({200, %{"totalResults" => 1, "Resources" => [%{"id" => ^id}]}} = find(c, f))

    assert {400, %{"scimType" => "invalidFilter"}} = find(c, ~s(userName sw "d"))

    # Entra ID's operations.
    ops = [
      %{op: "Replace", path: "displayName", value: "Dana Cohen"},
      %{op: "Add", path: ~s(emails[type eq "work"].value), value: "d.cohen@#{c.domain}"},
      %{op: "Replace", path: "title", value: "ignored"}
    ]

    assert {200, %{"displayName" => "Dana Cohen"}} =
             scim(c, :patch, "/Users/" <> id, %{Operations: ops})

    assert Core.get_user(id).email == "d.cohen@#{c.domain}"
    assert {400, _} = scim(c, :patch, "/Users/" <> id, %{Operations: [%{op: "x", path: "a"}]})
    assert {400, _} = scim(c, :patch, "/Users/" <> id, %{Operations: "x"})

    assert {200, %{"displayName" => "D L", "externalId" => "ext-2"}} =
             scim(c, :put, "/Users/" <> id, %{
               userName: "dana.upn@#{c.domain}",
               externalId: "ext-2",
               name: %{givenName: "D", familyName: "L"},
               emails: [%{value: "d.cohen@#{c.domain}"}]
             })

    assert {204, nil} = scim(c, :delete, "/Users/" <> id)
    assert {404, _} = scim(c, :get, "/Users/" <> id)
    assert {404, _} = scim(c, :get, "/Users/none")
  end

  test "disabled: signed out at once, no way back in until enabled", c do
    user = user_fixture(c.tenant, "tenant_user", %{email: "dana@#{c.domain}"})
    {201, %{"id" => id}} = scim(c, :post, "/Users", dana(c))
    {conn, _} = signed_in(build_conn(), user)
    assert conn |> get(~p"/app") |> html_response(200)
    link = Core.setup_token(user)

    # Okta's shape, then Entra ID's.
    off = %{Operations: [%{op: "replace", value: %{active: false}}]}
    assert {200, %{"active" => false}} = scim(c, :patch, "/Users/" <> id, off)
    assert conn |> get(~p"/app") |> redirected_to() == "/login"
    assert Core.account_from_setup_token(link) == :error

    s = Core.sso_settings(c.scope)
    claims = %{"sub" => "d", "email" => "dana@#{c.domain}"}
    assert Core.sso_sign_in(s, claims) == {:error, :disabled}

    on = %{Operations: [%{op: "Replace", path: "active", value: "True"}]}
    assert {200, %{"active" => true}} = scim(c, :patch, "/Users/" <> id, on)
    assert {:ok, %{id: ^id}} = Core.sso_sign_in(s, claims)
  end

  test "only the company's domains and people; an account it had is taken over", c do
    assert {400, _} =
             scim(c, :post, "/Users", dana(c, %{emails: [%{value: "dana@other.test"}]}))

    assert {400, _} = scim(c, :post, "/Users", %{displayName: "No name"})

    outside = user_fixture(c.tenant, "tenant_admin", %{email: "owner@elsewhere.test"})
    other = user_fixture(tenant_fixture(), "tenant_user", %{email: "x@#{c.domain}"})
    assert {404, _} = scim(c, :get, "/Users/" <> outside.id)
    assert {404, _} = scim(c, :delete, "/Users/" <> other.id)

    assert {409, _} =
             scim(c, :post, "/Users", dana(c, %{emails: [%{value: other.email}]}))

    had = user_fixture(c.tenant, "tenant_user", %{email: "dana@#{c.domain}"})
    assert {201, %{"id" => id}} = scim(c, :post, "/Users", dana(c))
    assert id == had.id

    # The last admin who can sign in stays.
    {:ok, _} = Core.set_user_active(c.scope, outside.id, false, c.admin)
    off = %{Operations: [%{op: "replace", path: "active", value: false}]}

    assert {400, %{"scimType" => "mutability"}} =
             scim(c, :patch, "/Users/" <> c.admin.id, off)

    assert {400, _} = scim(c, :delete, "/Users/" <> c.admin.id)
  end

  test "pages", c do
    for n <- 1..3, do: user_fixture(c.tenant, "tenant_user", %{email: "u#{n}@#{c.domain}"})
    {200, one} = scim(c, :get, "/Users?startIndex=1&count=2")
    {200, two} = scim(c, :get, "/Users?startIndex=3&count=2")
    assert one["totalResults"] == 4 and one["itemsPerPage"] == 2
    ids = Enum.map(one["Resources"] ++ two["Resources"], & &1["id"])
    assert length(Enum.uniq(ids)) == 4
    assert {200, %{"itemsPerPage" => 0}} = scim(c, :get, "/Users?count=0")
    assert {200, %{"Resources" => []}} = scim(c, :get, "/Groups")
  end

  test "the pages: a token shown once; a user disabled and enabled", c do
    {conn, _} = signed_in(build_conn(), c.admin)
    {:ok, view, _} = live(conn, ~p"/app/single-sign-on")
    html = view |> element("#new-scim-token") |> render_click()
    [token] = Regex.run(~r/scim_[\w-]{43}/, html)
    assert {200, _} = scim(%{c | token: token}, :get, "/Users")
    {:ok, view, html} = live(conn, ~p"/app/single-sign-on")
    refute html =~ token
    assert html =~ "Last request"
    view |> element("#revoke-scim-token") |> render_click()
    assert {401, _} = scim(%{c | token: token}, :get, "/Users")

    user = user_fixture(c.tenant, "tenant_user", %{email: "u@#{c.domain}"})
    {:ok, view, _} = live(conn, ~p"/app/users")
    assert view |> element("#set-active-#{user.id}") |> render_click() =~ "Disabled"

    login = post(build_conn(), ~p"/login", login: %{email: user.email, password: password()})
    assert html_response(login, 200) =~ "account is disabled"
    view |> element("#set-active-#{user.id}") |> render_click()
    refute Core.get_user(user.id).disabled_at
    assert Core.set_user_active(c.scope, c.admin.id, false, c.admin) == {:error, :self}
  end
end
