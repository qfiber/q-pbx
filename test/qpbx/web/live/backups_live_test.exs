defmodule QPBX.Web.BackupsLiveTest do
  @moduledoc "The backup page: recent runs, the failed run's output, the backups held."
  # Sets the health configuration, which is global.
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures

  setup %{conn: conn} do
    saved = Application.get_env(:qpbx, QPBX.Web.Health)
    on_exit(fn -> Application.put_env(:qpbx, QPBX.Web.Health, saved) end)
    {conn, _} = signed_in(conn, platform_admin_fixture())
    %{conn: conn}
  end

  defp status_dir(dir),
    do:
      Application.put_env(
        :qpbx,
        QPBX.Web.Health,
        Keyword.put(Application.get_env(:qpbx, QPBX.Web.Health, []), :backups, status_dir: dir)
      )

  test "not set up: says so", %{conn: conn} do
    status_dir(nil)
    {:ok, view, _} = live(conn, ~p"/platform/health/backups")
    assert has_element?(view, "#not-configured")
  end

  test "a failed run after a good one: both runs, the failure's output open, what is held",
       %{conn: conn} do
    dir = Path.join(System.tmp_dir!(), "qpbx-backup-page-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    status_dir(dir)

    File.write!(Path.join(dir, "db.history"), """
    {"ok": true, "at": 1764900000, "seconds": 75, "detail": "backup command end: completed"}
    not json
    {"ok": false, "at": 1764986400, "seconds": 3, "detail": "ERROR: [082]: unable to connect"}
    """)

    File.write!(
      Path.join(dir, "setup.json"),
      Jason.encode!(%{
        type: "s3",
        target: "s3://bucket/example.test at s3.example.test",
        db_time: "*-*-* 01:30:00",
        files_time: "*-*-* 02:30:00",
        keep_full: "4",
        keep_daily: "7",
        keep_weekly: "4",
        keep_monthly: "6",
        lock_days: "14"
      })
    )

    File.write!(Path.join(dir, "db-failed.log"), "P00 ERROR: [082]: unable to connect to sftp\n")

    File.write!(
      Path.join(dir, "db-info.txt"),
      "stanza: qpbx\n    full backup: 20261130-010000F\n"
    )

    {:ok, view, _} = live(conn, ~p"/platform/health/backups")
    assert has_element?(view, "#run-db-0", "Failed")
    assert has_element?(view, "#run-db-0", "unable to connect")
    assert has_element?(view, "#run-db-1", "Succeeded")
    assert has_element?(view, "#run-db-1", "1:15")
    refute has_element?(view, "#run-db-2")
    assert has_element?(view, "#failed-log-db[open]", "unable to connect to sftp")
    assert has_element?(view, "#info-db", "20261130-010000F")
    assert has_element?(view, "#backup-files", "No backup has run yet.")
    assert has_element?(view, "#setup", "s3://bucket/example.test at s3.example.test")
    assert has_element?(view, "#setup", "Database 01:30, files 02:30")
    assert has_element?(view, "#lock", "younger than 14 days")
  end

  test "back up now: the request for the root job, audited; refused while one runs; the API too",
       %{conn: conn} do
    dir = Path.join(System.tmp_dir!(), "qpbx-backup-page-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    status_dir(dir)

    {:ok, view, _} = live(conn, ~p"/platform/health/backups")
    assert view |> element("#run-db") |> render_click() =~ "Started."
    assert File.exists?(Path.join(dir, "request-db"))
    assert Enum.any?(QPBX.Core.list_audit_logs(), &(&1.action == "backup.requested"))

    # The job marks its run; the page shows it, and a second start is refused.
    File.rm!(Path.join(dir, "request-db"))
    File.write!(Path.join(dir, "files.running"), "#{System.os_time(:second)}")
    {:ok, view, _} = live(conn, ~p"/platform/health/backups")
    assert has_element?(view, "#running-files", "Running")
    refute has_element?(view, "#run-files")

    admin = platform_admin_fixture()
    scope = QPBX.Core.scope_for(admin)
    {_, key} = api_key_fixture(scope, ["read", "admin"])
    api = fn c -> c |> recycle() |> put_req_header("authorization", "Bearer " <> key) end
    assert conn |> api.() |> post(~p"/v1/backups/db/run") |> response(204)
    assert File.exists?(Path.join(dir, "request-db"))
    assert conn |> api.() |> post(~p"/v1/backups/files/run") |> json_response(422)
    assert conn |> api.() |> post(~p"/v1/backups/etc/run") |> json_response(422)
    {_, read_only} = api_key_fixture(scope, ["read"])

    assert conn
           |> recycle()
           |> put_req_header("authorization", "Bearer " <> read_only)
           |> post(~p"/v1/backups/db/run")
           |> response(403)
  end

  test "turned on from the page: saved, asked of the server, then a failure shown; the API",
       %{conn: conn} do
    root = Path.join(System.tmp_dir!(), "qpbx-backup-on-#{System.unique_integer([:positive])}")
    dir = Path.join(root, "backup-status")
    setup = Path.join(root, "backup-setup")
    File.mkdir_p!(dir)
    File.mkdir_p!(setup)
    File.write!(Path.join(setup, "ssh-key.pub"), "ssh-ed25519 AAAA qpbx-backup@test\n")
    on_exit(fn -> File.rm_rf!(root) end)
    status_dir(dir)

    {:ok, view, _} = live(conn, ~p"/platform/health/backups")

    [_, password] =
      Regex.run(~r/id="backup-password"[^>]*>\s*([A-Za-z0-9_-]+)/, render(view))

    s3 = %{
      "type" => "s3",
      "s3_endpoint" => "s3.example.test",
      "s3_port" => "443",
      "s3_bucket" => "qpbx-backups",
      "s3_region" => "auto",
      "s3_access_key" => "AKIDEXAMPLE",
      "s3_secret_key" => "secret/key+1",
      "s3_uri_style" => "path",
      "lock_days" => "0"
    }

    view |> form("#backup-form", backup: Map.put(s3, "stored", "false")) |> render_submit()
    refute File.exists?(Path.join(setup, "request"))

    view |> form("#backup-form", backup: Map.put(s3, "stored", "true")) |> render_submit()
    assert File.exists?(Path.join(setup, "request"))
    assert has_element?(view, "#backups-applying")
    saved = QPBX.Core.backup_settings()
    assert {saved.type, saved.s3_secret_key, saved.password} == {"s3", "secret/key+1", password}

    File.rm!(Path.join(setup, "request"))

    File.write!(
      Path.join(setup, "result.json"),
      ~s({"ok": false, "at": 1, "detail": "bucket not found"})
    )

    {:ok, view, _} = live(conn, ~p"/platform/health/backups")
    assert view |> element("#backups-failed") |> render() =~ "bucket not found"
    assert render(view) =~ password

    scope = QPBX.Core.scope_for(platform_admin_fixture())
    {_, key} = api_key_fixture(scope, ["read", "admin"])
    api = fn c -> c |> recycle() |> put_req_header("authorization", "Bearer " <> key) end

    assert %{"data" => %{"state" => "failed", "ssh_key" => "ssh-ed25519 AAAA qpbx-backup@test"}} =
             conn |> api.() |> get(~p"/v1/backups/setup") |> json_response(200)

    sftp = %{type: "sftp", sftp_host: "backup.example.test", password: "short"}

    assert %{"error" => _} =
             conn |> api.() |> post(~p"/v1/backups/setup", sftp) |> json_response(422)

    assert %{"data" => %{"state" => "applying"}} =
             conn
             |> api.()
             |> post(~p"/v1/backups/setup", %{sftp | password: String.duplicate("p", 20)})
             |> json_response(200)

    File.write!(Path.join(dir, "setup.json"), ~s({"type": "sftp"}))

    assert %{"error" => %{"code" => "already_on"}} =
             conn
             |> api.()
             |> post(~p"/v1/backups/setup", %{sftp | password: String.duplicate("p", 20)})
             |> json_response(422)
  end

  test "the health page links to it", %{conn: conn} do
    # The cached result is shared: other tests leave theirs.
    :ok =
      QPBX.Web.Health.put(%{
        status: "degraded",
        components: %{backups: %{status: :error, detail: "db: last run failed"}},
        checked_at: nil
      })

    {:ok, view, _} = live(conn, ~p"/platform/health")

    assert view
           |> element("#backup-details")
           |> render_click()
           |> follow_redirect(conn)
           |> elem(0) == :ok
  end
end
