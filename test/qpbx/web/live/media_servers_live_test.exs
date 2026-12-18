defmodule QPBX.Web.MediaServersLiveTest do
  @moduledoc "A cell's media servers on Server health (#31): drained and put back, audited."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Telephony.Media

  setup do
    old = Application.get_env(:qpbx, Media)
    Application.put_env(:qpbx, Media, hosts: ["10.9.0.1", "10.9.0.2"])
    Media.sync()

    on_exit(fn ->
      Application.put_env(:qpbx, Media, old || [])
      Media.sync()
    end)
  end

  test "a platform admin drains a media server and puts it back; never the last one", %{
    conn: conn
  } do
    admin = platform_admin_fixture()
    {conn, _} = signed_in(conn, admin)
    {:ok, view, html} = live(conn, ~p"/platform/health")
    assert html =~ "Media servers" and html =~ "10.9.0.2"

    html = view |> element("#drain-10\\.9\\.0\\.2") |> render_click()
    assert html =~ "10.9.0.2 is drained."
    assert [%{draining: false}, %{host: "10.9.0.2", draining: true}] = Media.servers()
    assert has_element?(view, "#back-10\\.9\\.0\\.2")

    # The other one is now the last taking calls.
    html = view |> element("#drain-10\\.9\\.0\\.1") |> render_click()
    assert html =~ "the last media server taking calls"
    assert [%{draining: false}, _] = Media.servers()

    view |> element("#back-10\\.9\\.0\\.2") |> render_click()
    assert Enum.all?(Media.servers(), &(not &1.draining))

    actions =
      QPBX.Repo.all(
        from l in QPBX.Core.AuditLog,
          where: l.actor_id == ^admin.id and like(l.action, "media_server.%"),
          order_by: l.inserted_at,
          select: {l.action, l.changes}
      )

    assert actions == [
             {"media_server.drain", %{"host" => "10.9.0.2"}},
             {"media_server.back", %{"host" => "10.9.0.2"}}
           ]
  end

  test "through the API with a platform key: listed, drained, put back; a tenant key refused" do
    plat = QPBX.Core.scope_for(platform_admin_fixture())
    key = api_token_fixture(plat, ~w(read write admin))

    api = fn token, method, path, body ->
      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer " <> token)
        |> put_req_header("accept", "application/json")

      conn = if body, do: put_req_header(conn, "content-type", "application/json"), else: conn
      conn = dispatch(conn, @endpoint, method, path, body && Jason.encode!(body))
      {conn.status, conn.resp_body != "" && Jason.decode!(conn.resp_body)}
    end

    assert {200,
            %{"data" => [%{"host" => "10.9.0.1", "draining" => false, "channels" => nil} | _]}} =
             api.(key, :get, "/v1/media-servers", nil)

    assert {200, %{"data" => %{"host" => "10.9.0.2", "draining" => true}}} =
             api.(key, :patch, "/v1/media-servers/10.9.0.2", %{draining: true})

    assert {422, %{"error" => %{"code" => "last_active"}}} =
             api.(key, :patch, "/v1/media-servers/10.9.0.1", %{draining: true})

    assert {404, _} = api.(key, :patch, "/v1/media-servers/10.9.0.9", %{draining: false})
    assert {400, _} = api.(key, :patch, "/v1/media-servers/10.9.0.2", %{draining: "yes"})

    assert {200, %{"data" => %{"draining" => false}}} =
             api.(key, :patch, "/v1/media-servers/10.9.0.2", %{draining: false})

    tenant = QPBX.Core.scope_for(user_fixture(tenant_fixture()))

    assert {403, _} =
             api.(api_token_fixture(tenant, ~w(read write)), :get, "/v1/media-servers", nil)
  end

  test "one media server: listed, nothing to drain to", %{conn: conn} do
    Application.put_env(:qpbx, Media, hosts: ["10.9.0.1"])
    Media.sync()
    {conn, _} = signed_in(conn, platform_admin_fixture())
    {:ok, view, _} = live(conn, ~p"/platform/health")
    assert has_element?(view, "#media-10\\.9\\.0\\.1", "Not connected")
    refute has_element?(view, "#drain-10\\.9\\.0\\.1")
    assert Media.drain("10.9.0.1", true, {:system, "t"}) == {:error, :last_active}
  end
end
