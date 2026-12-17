defmodule QPBX.Core.ServerUpdatesTest do
  @moduledoc """
  Operating system updates (#72): read from a server, told at once and once, then weekly, off;
  the message on platform pages only.
  """
  # Sets where the results are read from, which is global.
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Events, Repo}
  alias QPBX.Core.{ServerUpdate, ServerUpdates}
  alias QPBX.Events.ServerUpdatesWaiting

  setup do
    dir = Path.join(System.tmp_dir!(), "qpbx-os-updates-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "requests"))
    Application.put_env(:qpbx, ServerUpdates, dir: dir)

    on_exit(fn ->
      File.rm_rf!(dir)
      Application.delete_env(:qpbx, ServerUpdates)
    end)

    Events.subscribe(ServerUpdatesWaiting)
    %{dir: dir}
  end

  @plain %{"name" => "tzdata", "old" => "1", "new" => "2", "security" => false}
  @security %{"name" => "openssl", "old" => "3.5.1", "new" => "3.5.2", "security" => true}

  defp found(dir, attrs) do
    result =
      Map.merge(
        %{
          "name" => "pbx1",
          "checked_at" => System.os_time(:second),
          "error" => nil,
          "packages" => [],
          "restart" => nil
        },
        attrs
      )

    File.write!(Path.join(dir, "status.json"), Jason.encode!(result))
    ServerUpdates.sweep()
  end

  defp asked?(dir), do: File.exists?(Path.join(dir, "requests/check"))

  test "a check is asked for when there was none, and when the last one is old", %{dir: dir} do
    ServerUpdates.sweep()
    assert asked?(dir) and Core.list_server_updates() == []

    File.rm!(Path.join(dir, "requests/check"))
    found(dir, %{"checked_at" => System.os_time(:second) - 23 * 3600})
    refute asked?(dir)
    found(dir, %{"checked_at" => System.os_time(:second) - 25 * 3600})
    assert asked?(dir)

    File.rm!(Path.join(dir, "requests/check"))
    {:ok, _} = Core.update_platform_settings(%{os_update_checks: 14}, {:system, "t"})
    found(dir, %{"checked_at" => System.os_time(:second) - 13 * 3600})
    assert asked?(dir)
  end

  test "ordinary updates weekly; a security one and a restart at once, each once", %{dir: dir} do
    found(dir, %{"packages" => [@plain]})
    assert_received {:event, %ServerUpdatesWaiting{urgent: false, servers: [%{updates: 1}]}}
    found(dir, %{"packages" => [@plain]})
    refute_received {:event, %ServerUpdatesWaiting{}}

    found(dir, %{"packages" => [@security, @plain]})

    assert_received {:event,
                     %ServerUpdatesWaiting{urgent: true, servers: [%{security: ["openssl"]}]}}

    restart = %{"since" => System.os_time(:second), "what" => "nginx"}
    found(dir, %{"restart" => restart})
    assert_received {:event, %ServerUpdatesWaiting{urgent: true, servers: [%{restart: "nginx"}]}}
    found(dir, %{"restart" => restart})
    refute_received {:event, %ServerUpdatesWaiting{}}

    week_ago = DateTime.utc_now() |> DateTime.add(-7, :day) |> DateTime.truncate(:second)
    Repo.update_all(ServerUpdate, set: [weekly_told_at: week_ago])
    found(dir, %{"restart" => restart})
    assert_received {:event, %ServerUpdatesWaiting{urgent: false}}

    found(dir, %{})
    assert Core.waiting_server_updates() == []
    refute_received {:event, %ServerUpdatesWaiting{}}
  end

  test "notifications off: nobody told, until they are on again", %{dir: dir} do
    {:ok, _} = Core.update_platform_settings(%{os_update_alerts: false}, {:system, "t"})
    found(dir, %{"packages" => [@security]})
    refute_received {:event, %ServerUpdatesWaiting{}}
    assert [_] = Core.waiting_server_updates()

    {:ok, _} = Core.update_platform_settings(%{os_update_alerts: true}, {:system, "t"})
    ServerUpdates.sweep()
    assert_received {:event, %ServerUpdatesWaiting{urgent: true}}
  end

  test "the platform's pages show it, a company's do not; the API", %{conn: conn, dir: dir} do
    found(dir, %{"packages" => [@security]})

    {admin, _} = signed_in(conn, platform_admin_fixture())
    {:ok, view, _} = live(admin, ~p"/platform/health")
    assert has_element?(view, "#server-updates-banner", "pbx1")
    assert has_element?(view, "#server-updates", "openssl 3.5.1 → 3.5.2")
    view |> element("#check-updates") |> render_click()
    assert asked?(dir)

    {tenant, _} = signed_in(conn, user_fixture())
    {:ok, view, _} = live(tenant, ~p"/app")
    refute has_element?(view, "#server-updates-banner")

    {_, token} = api_key_fixture(%Core.Scope{kind: :platform}, ["read", "admin"])
    api = put_req_header(build_conn(), "authorization", "Bearer #{token}")

    assert [%{"name" => "pbx1"} = row] =
             json_response(get(api, ~p"/v1/server-updates"), 200)["data"]

    refute row["told_about"]
    assert response(post(api, ~p"/v1/server-updates/check"), 204)
  end

  test "the alert's words" do
    event = %ServerUpdatesWaiting{
      urgent: true,
      at: DateTime.utc_now(),
      servers: [%{name: "pbx1", updates: 2, security: ["openssl"], restart: nil}]
    }

    assert [{:raise, %{kind: "os_security_update", message: m}}] =
             QPBX.Notify.Sources.actions(event)

    assert m =~ "pbx1: updates waiting: 2, of them for security: openssl."
    assert QPBX.Notify.Catalogue.kind("os_security_update") |> elem(2) == [:platform_admins]
  end
end
