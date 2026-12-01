defmodule QPBX.Web.TenantImportLiveTest do
  @moduledoc "Platform admin: a FreePBX backup uploaded into a tenant, checked, imported; the API."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Migration.FreePBXSample

  @actor {:system, "test"}

  defp signed_in(conn, account) do
    secret = Core.new_totp_secret()
    {:ok, account} = Core.enable_totp(account, secret, totp_code(secret, -1))
    QPBX.Repo.update!(Ecto.Changeset.change(account, totp_last_used_at: ~U[2000-01-01 00:00:00Z]))
    conn = post(conn, ~p"/platform/login", login: %{email: account.email, password: password()})
    {recycle(post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)})), account}
  end

  test "upload, the dry run, the import; the API's dry run", %{conn: conn} do
    {conn, admin} = signed_in(conn, platform_admin_fixture())
    t = tenant_fixture()
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    path = FreePBXSample.write!()
    on_exit(fn -> File.rm(path) end)

    {:ok, view, _} = live(conn, ~p"/platform/tenants/#{t.id}/import")

    backup =
      file_input(view, "#upload-form", :backup, [
        %{name: "backup.tar.gz", content: File.read!(path), type: "application/gzip"}
      ])

    render_upload(backup, "backup.tar.gz")
    html = view |> form("#upload-form") |> render_submit()

    assert html =~ "What the import would do" and html =~ "201 Dana" and
             html =~ "Not carried over"

    assert Core.list_extensions(scope) == []

    html = view |> element("#do-import") |> render_click()
    assert html =~ "What was imported"
    assert length(Core.list_extensions(scope)) == 3

    {:ok, _, token} =
      Core.create_api_key(
        %Core.Scope{kind: :platform},
        %{name: "p", scopes: ~w(read write admin)},
        admin
      )

    resp =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/gzip")
      |> post("/v1/tenants/#{t.id}/freepbx-import", File.read!(path))

    assert %{"data" => %{"items" => items}} = json_response(resp, 200)
    assert Enum.any?(items, &(&1["kind"] == "extension" and &1["status"] == "exists"))
    _ = @actor
  end
end
