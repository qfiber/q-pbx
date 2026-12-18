defmodule QPBX.Web.ApiKeysLiveTest do
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  defp create(view, scopes, code) do
    view
    |> form("#api-key-form", api_key: key_form(scopes, code))
    |> render_submit()

    view
    |> element("#new-token-value")
    |> render()
    |> then(&Regex.run(~r/qpbx_[\w-]+/, &1))
    |> hd()
  end

  defp key_form(scopes, code),
    do: %{
      name: "CRM",
      scopes: scopes,
      expires_in: "30",
      current_password: password(),
      current_code: code
    }

  # Signed in, with recovery codes to give as the current code.
  defp signed_in_with_codes(conn, account) do
    {conn, account} = signed_in(conn, account)
    {:ok, _, codes} = Core.first_recovery_codes(account)
    {conn, codes}
  end

  test "a tenant admin creates a key (shown once), it works, then revokes it", %{conn: conn} do
    admin = user_fixture(tenant_fixture(), "tenant_admin")
    {conn, [code | _]} = signed_in_with_codes(conn, admin)
    {:ok, view, _} = live(conn, ~p"/app/api-keys")

    assert view
           |> form("#api-key-form", api_key: key_form([""], code))
           |> render_submit() =~ "pick at least one scope"

    # A key acts without a second factor: making one needs a current code.
    assert view
           |> form("#api-key-form", api_key: key_form(["read"], "aaaaa-aaaaa"))
           |> render_submit() =~ "is not valid"

    token = create(view, ["read"], code)
    assert {:ok, key} = Core.authenticate_api_key(token)
    assert key.tenant_id == admin.tenant_id
    assert key.scopes == ["read"]

    assert view |> element("#mcp-connect") |> render() =~
             "/mcp --header &quot;Authorization: Bearer #{token}"

    # Reloaded, the page lists the key by its prefix only.
    {:ok, view, html} = live(conn, ~p"/app/api-keys")
    refute html =~ token
    assert html =~ key.prefix

    view |> element("#revoke-#{key.id}") |> render_click()
    assert {:error, :invalid} = Core.authenticate_api_key(token)
  end

  test "a tenant user cannot open the page", %{conn: conn} do
    user = user_fixture(tenant_fixture(), "tenant_user")

    assert {:error, {:redirect, %{to: "/app"}}} =
             live(signed_in_conn(conn, user), ~p"/app/api-keys")
  end

  test "a platform admin creates a platform key", %{conn: conn} do
    {conn, [code | _]} = signed_in_with_codes(conn, platform_admin_fixture())
    {:ok, view, _} = live(conn, ~p"/platform/api-keys")
    token = create(view, ["read", "admin"], code)
    assert {:ok, %{tenant_id: nil, scopes: ["read", "admin"]}} = Core.authenticate_api_key(token)
  end
end
