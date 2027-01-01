defmodule QPBX.Web.ServerInfoTest do
  @moduledoc "The server's facts for the platform pages: the release file, versions, /proc."
  # Sets the release folder, which is global.
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Web.ServerInfo

  setup do
    dir = Path.join(System.tmp_dir!(), "qpbx-server-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    saved = Application.get_env(:qpbx, ServerInfo)
    Application.put_env(:qpbx, ServerInfo, status_dir: dir)

    on_exit(fn ->
      File.rm_rf!(dir)
      Application.put_env(:qpbx, ServerInfo, saved || [])
    end)

    %{dir: dir}
  end

  defp write_release(dir, map),
    do: File.write!(Path.join(dir, "release.json"), Jason.encode!(map))

  test "the release file: version, newest, last upgrade; none or broken is nil", %{dir: dir} do
    assert ServerInfo.release() == nil
    File.write!(Path.join(dir, "release.json"), "{not json")
    assert ServerInfo.release() == nil

    write_release(dir, %{
      version: "v0.1.0-pre.30",
      newest: "v0.1.0-pre.31",
      checked_at: 1_796_400_000,
      last: %{
        result: "rolled back",
        from: "v0.1.0-pre.29",
        to: "v0.1.0-pre.30",
        reason: "health",
        at: "x"
      }
    })

    assert %{version: "v0.1.0-pre.30", newest: "v0.1.0-pre.31", last: %{result: "rolled back"}} =
             ServerInfo.release()
  end

  test "newer?: versions compared, not text" do
    assert ServerInfo.newer?("v0.1.0-pre.10", "v0.1.0-pre.9")
    assert ServerInfo.newer?("v0.2.0", "v0.1.0-pre.31")
    refute ServerInfo.newer?("v0.1.0-pre.31", "v0.1.0-pre.31")
    refute ServerInfo.newer?(nil, "v0.1.0")
    refute ServerInfo.newer?("garbage", "v0.1.0")
  end

  test "memory from /proc/meminfo; the system read from this machine" do
    assert ServerInfo.meminfo("MemTotal:  2048 kB\nMemFree: 1 kB\nMemAvailable:   1024 kB\n") ==
             %{total: 2_097_152, available: 1_048_576}

    assert %{cpus: n, uptime: up} = ServerInfo.system()
    assert n >= 1 and is_integer(up)
  end

  test "Settings > Updates: the release, a newer one and the last upgrade; unknown without the file",
       %{conn: conn, dir: dir} do
    {conn, _} = signed_in(conn, platform_admin_fixture())
    {:ok, view, _} = live(conn, ~p"/platform/settings")
    assert has_element?(view, "#release-unknown")

    write_release(dir, %{
      version: "v0.1.0-pre.30",
      newest: "v0.1.0-pre.31",
      checked_at: 1_796_400_000,
      last: %{
        result: "upgraded",
        from: "v0.1.0-pre.29",
        to: "v0.1.0-pre.30",
        reason: "",
        at: "2026-12-05"
      }
    })

    {:ok, view, _} = live(conn, ~p"/platform/settings")
    assert has_element?(view, "#release", "v0.1.0-pre.30")
    assert has_element?(view, "#newest", "Run qpbx upgrade on the server")
    assert has_element?(view, "#last-upgrade", "Upgraded")
  end

  test "Server health: the server section; the monitoring token only when shown", %{conn: conn} do
    {conn, _} = signed_in(conn, platform_admin_fixture())
    {:ok, view, html} = live(conn, ~p"/platform/health")
    assert has_element?(view, "#server #uptime")
    refute has_element?(view, "#rtp-ports")
    assert has_element?(view, "#monitor-url", "/health/details")
    token = Application.get_env(:qpbx, :health_token)
    refute html =~ token
    assert view |> element("#show-token") |> render_click() =~ token
  end

  test "Server health: the audio ports to forward", %{conn: conn, dir: dir} do
    Application.put_env(:qpbx, ServerInfo, status_dir: dir, rtp_ports: "23000-32768")
    {conn, _} = signed_in(conn, platform_admin_fixture())
    {:ok, view, _} = live(conn, ~p"/platform/health")
    assert has_element?(view, "#rtp-ports", "23000-32768")
  end
end
