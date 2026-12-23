defmodule QPBX.Web.TenantImportLiveTest do
  @moduledoc "Platform admin: a FreePBX backup or FusionPBX export uploaded into a tenant, checked, imported; the API."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Migration.{FreePBXSample, FusionPBXSample}

  @actor {:system, "test"}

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
             html =~ "Not imported"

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

  test "a FusionPBX export on the same page; its API", %{conn: conn} do
    {conn, admin} = signed_in(conn, platform_admin_fixture())
    t = tenant_fixture()
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))

    path =
      FusionPBXSample.write!(%{
        "v_extensions" => [
          %{
            "extension" => "301",
            "effective_caller_id_name" => "Front",
            "password" => "Fusion-pass-301"
          }
        ]
      })

    on_exit(fn -> File.rm(path) end)

    {:ok, view, _} = live(conn, ~p"/platform/tenants/#{t.id}/import")

    view
    |> file_input("#upload-form", :backup, [
      %{name: "dental.tar.gz", content: File.read!(path), type: "application/gzip"}
    ])
    |> render_upload("dental.tar.gz")

    assert view |> form("#upload-form") |> render_submit() =~ "301 Front"
    view |> element("#do-import") |> render_click()
    assert [%{number: "301"}] = Core.list_extensions(scope)

    {:ok, _, token} =
      Core.create_api_key(
        %Core.Scope{kind: :platform},
        %{name: "p", scopes: ~w(read write admin)},
        admin
      )

    post = fn url ->
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/gzip")
      |> post(url, File.read!(path))
    end

    assert %{"data" => %{"items" => items}} =
             json_response(post.("/v1/tenants/#{t.id}/fusionpbx-import"), 200)

    assert %{"status" => "exists"} = Enum.find(items, &(&1["kind"] == "extension"))

    assert json_response(post.("/v1/tenants/#{t.id}/freepbx-import"), 400)["error"]["message"] =~
             "not a FreePBX backup"
  end

  test "a 3CX backup on the same page; its API", %{conn: conn} do
    conn = signed_in_conn(conn, platform_admin_fixture())
    token = api_token_fixture(%Core.Scope{kind: :platform}, ~w(read write admin))
    t = tenant_fixture()
    zip = File.read!("test/fixtures/migration/3cx-20.zip")
    {:ok, view, _} = live(conn, ~p"/platform/tenants/#{t.id}/import")

    upload = fn content ->
      view
      |> file_input("#upload-form", :backup, [
        %{name: "clinic.zip", content: content, type: "application/zip"}
      ])
      |> render_upload("clinic.zip")

      view |> form("#upload-form") |> render_submit()
    end

    assert upload.("PK but no zip") =~ "could not be read"
    assert upload.(zip) =~ "101 Dana Reception"
    assert view |> element("#do-import") |> render_click() =~ "What was imported"

    post = fn body ->
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/zip")
      |> post("/v1/tenants/#{t.id}/threecx-import", body)
    end

    assert %{"data" => %{"items" => items}} = json_response(post.(zip), 200)
    assert %{"status" => "exists"} = Enum.find(items, &(&1["kind"] == "extension"))
    assert json_response(post.("nothing"), 400)["error"]["message"] =~ "not a 3CX backup"
  end
end
