defmodule QPBX.Web.Health.ChecksTest do
  use QPBX.DataCase, async: true
  alias QPBX.Core.Disk
  alias QPBX.Web.Health
  alias QPBX.Web.Health.Checks

  test "postgres and oban backlog are ok against the test database" do
    assert {:ok, _} = Checks.postgres([])
    assert {:ok, "0 waiting"} = Checks.oban_backlog([])
    assert {:warning, _} = Checks.oban_backlog(warn: 0)
  end

  test "df output parsing and thresholds" do
    out = "Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/x 1000 900 100 90% /\n"
    assert {:ok, 10} = Disk.parse_df(out)
    assert {:error, _} = Disk.parse_df("garbage")
    assert {:ok, _} = Checks.disk(paths: ["/"], warn_percent: 0, error_percent: 0)
    assert {:error, _} = Checks.disk(paths: ["/"], warn_percent: 101, error_percent: 101)
    assert {:error, _} = Checks.disk(paths: ["/does/not/exist"])
  end

  test "certificate expiry from a real PEM" do
    dir = Path.join(System.tmp_dir!(), "qpbx-cert-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    pem = fn days ->
      path = Path.join(dir, "c#{days}.pem")
      key = X509Helper.self_signed(days)
      File.write!(path, key)
      path
    end

    assert {:ok, "expires in " <> _} = Checks.certificate(path: pem.(60))
    assert {:warning, _} = Checks.certificate(path: pem.(5))
    assert {:error, "cannot read" <> _} = Checks.certificate(path: Path.join(dir, "missing.pem"))
    assert {:not_configured, _} = Checks.certificate([])
  end

  test "tenant certificates: a failing renewal is named" do
    dir = Path.join(System.tmp_dir!(), "qpbx-tenants-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)

    put = fn domain, days ->
      File.mkdir_p!(Path.join(dir, domain))
      File.write!(Path.join([dir, domain, "fullchain.pem"]), X509Helper.self_signed(days))
    end

    main = Path.join(dir, "main.pem")
    File.mkdir_p!(dir)
    File.write!(main, X509Helper.self_signed(60))
    put.("a.pbx.test", 60)
    put.("b.pbx.test", 60)
    assert {:ok, detail} = Checks.certificate(path: main, tenants_dir: dir)
    assert detail =~ "2 of 2 tenant certificates fine"

    put.("c.pbx.test", 3)
    assert {:warning, detail} = Checks.certificate(path: main, tenants_dir: dir)
    assert detail =~ "2 of 3 tenant certificates fine" and detail =~ "c.pbx.test: expires in"
    # No tenant folder yet (wildcard mode): only the main certificate counts.
    assert {:ok, _} = Checks.certificate(path: main, tenants_dir: Path.join(dir, "none"))
  end

  test "freeswitch and kamailio report errors when nothing listens, not_configured when unset" do
    assert {:not_configured, _} = Checks.freeswitch([])
    assert {:not_configured, _} = Checks.kamailio([])
    # Port 1 on localhost: nothing listens there.
    assert {:error, _} = Checks.freeswitch(event_socket: {"127.0.0.1", 1})
    assert {:error, _} = Checks.kamailio(jsonrpc_url: "http://127.0.0.1:1/RPC")
    assert {:not_configured, _} = Checks.nginx([])
    assert {:error, _} = Checks.nginx(address: {"127.0.0.1", 1})
  end

  test "firewall: the last reconcile's result" do
    assert {status, _} = Checks.firewall([])
    assert status in [:ok, :not_configured, :warning, :error]
  end

  test "Kamailio's shared memory: low under 20% or 16 MB free" do
    mb = 1_048_576

    assert {:ok, "answering, 80 of 256 MB" <> _} =
             Checks.shm(%{"total" => 256 * mb, "free" => 80 * mb})

    # The day it ran short: 10 of 64 MB.
    assert {:error, "low: 10 of 64 MB" <> _} =
             Checks.shm(%{"total" => 64 * mb, "free" => 10 * mb})

    assert {:error, _} = Checks.shm(%{"total" => 1024 * mb, "free" => 15 * mb})
    assert {:ok, "answering"} = Checks.shm(%{})
  end

  test "freeswitch is ok when the event socket accepts connections" do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false])
    {:ok, port} = :inet.port(listen)
    assert {:ok, _} = Checks.freeswitch(event_socket: {"127.0.0.1", port})
    :gen_tcp.close(listen)
  end

  test "overall status rules" do
    ok = %{status: :ok, detail: ""}
    assert Health.overall(%{postgres: ok, disk: ok}) == "ok"
    assert Health.overall(%{postgres: ok, disk: %{ok | status: :warning}}) == "degraded"
    assert Health.overall(%{postgres: ok, disk: %{ok | status: :error}}) == "degraded"
    assert Health.overall(%{postgres: %{ok | status: :error}, disk: ok}) == "down"
    assert Health.overall(%{postgres: ok, freeswitch: %{ok | status: :not_configured}}) == "ok"
  end

  test "a check that raises is a failed check, the others go on" do
    %{components: c} = Health.run(emergency: [coverage: :broken])
    assert %{status: :error, detail: "check failed: " <> _} = c.emergency
    assert c.postgres.status == :ok
  end

  test "a hanging check is reported as timed out" do
    # Kamailio URL on a port that accepts but never answers.
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false])
    {:ok, port} = :inet.port(listen)
    result = Health.run(kamailio: [jsonrpc_url: "http://127.0.0.1:#{port}/RPC"])
    assert result.components.kamailio.status == :error
    assert result.status == "down"
    :gen_tcp.close(listen)
  end

  test "backups: not configured, missing, failed, stale and fresh" do
    assert {:not_configured, _} = Checks.backups([])
    dir = Path.join(System.tmp_dir!(), "qpbx-backup-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    now = System.os_time(:second)
    put = fn kind, map -> File.write!(Path.join(dir, kind <> ".json"), Jason.encode!(map)) end

    assert {:not_configured, _} = Checks.backups(status_dir: dir)
    put.("setup", %{type: "s3"})
    assert {:error, detail} = Checks.backups(status_dir: dir)
    assert detail =~ "db: no backup yet"
    put.("db", %{ok: true, at: now - 3600})
    put.("files", %{ok: true, at: now - 7200})
    assert {:ok, "db: 1 h ago, files: 2 h ago"} = Checks.backups(status_dir: dir)
    put.("files", %{ok: true, at: now - 30 * 3600})
    assert {:warning, _} = Checks.backups(status_dir: dir)
    # A cell's other app servers ask the one that runs them.
    assert {:warning, _} = Checks.backups(status_dir: dir, node: to_string(node()))
    assert {:error, "the server" <> _} = Checks.backups(status_dir: dir, node: "qpbx@192.0.2.1")
    put.("files", %{ok: false, at: now, detail: "repository unreachable"})
    assert {:error, detail} = Checks.backups(status_dir: dir)
    assert detail =~ "files: last run failed (repository unreachable)"
  end

  describe "sip_dns" do
    @edges ["sip-a.pbx.test", "198.51.100.2"]
    # Site A by name, site B by an address its target resolves to; every service, A preferred.
    defp records("_sips._tcp." <> _),
      do: [{10, 0, 5061, ~c"sip-a.pbx.test"}, {20, 0, 5061, ~c"sip-b.pbx.test"}]

    defp records(_), do: [{10, 0, 5060, ~c"sip-a.pbx.test"}, {20, 0, 5060, ~c"sip-b.pbx.test"}]
    defp resolve("sip-b.pbx.test"), do: ["198.51.100.2"]
    defp resolve(_), do: []

    defp sip_dns(lookup),
      do: Checks.sip_dns(name: "sip.pbx.test", edges: @edges, lookup: lookup, resolve: &resolve/1)

    test "every edge on its port, site A preferred" do
      assert {:ok, _} = sip_dns(&records/1)
    end

    test "an edge missing, a wrong port or site B preferred is a warning that says so" do
      no_b = fn n -> Enum.take(records(n), 1) end
      assert {:warning, why} = sip_dns(no_b)
      assert why =~ "_sip._udp.sip.pbx.test: no 198.51.100.2:5060"

      swapped = fn n -> for {p, w, port, t} <- records(n), do: {30 - p, w, port, t} end
      assert {:warning, why} = sip_dns(swapped)
      assert why =~ "sip-a.pbx.test not preferred"

      tls_on_5060 = fn n -> for {p, w, _, t} <- records(n), do: {p, w, 5060, t} end
      assert {:warning, why} = sip_dns(tls_on_5060)
      assert why =~ "_sips._tcp.sip.pbx.test: no sip-a.pbx.test:5061"
    end

    test "not set up with one edge" do
      assert {:not_configured, _} = Checks.sip_dns(name: "sip.pbx.test", edges: ["a"])
      assert {:not_configured, _} = Checks.sip_dns([])
    end
  end
end
