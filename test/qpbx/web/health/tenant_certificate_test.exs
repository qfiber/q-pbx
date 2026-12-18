defmodule QPBX.Web.Health.TenantCertificateTest do
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Web.Health.Checks
  alias QPBX.Web.Health.TenantCertificate

  setup do
    dir = Path.join(System.tmp_dir!(), "qpbx-tenant-cert-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  defp status(dir, domain, name, text, age \\ 0) do
    path = Path.join([dir, domain, name])
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, text <> "\n")
    File.touch!(path, System.os_time(:second) - age)
  end

  test "states from the script's files; old ones count as nothing", %{dir: dir} do
    assert TenantCertificate.state("x.pbx.test", nil) == :none
    assert TenantCertificate.state("x.pbx.test", dir) == :pending
    status(dir, "w.pbx.test", "waiting", "no DNS record for w.pbx.test; point it at 198.51.100.7")
    assert {:waiting, "no DNS record" <> _} = TenantCertificate.state("w.pbx.test", dir)
    status(dir, "f.pbx.test", "failed", "403 unauthorized")
    assert TenantCertificate.state("f.pbx.test", dir) == {:failed, "403 unauthorized"}
    status(dir, "old.pbx.test", "waiting", "stale", 3600)
    assert TenantCertificate.state("old.pbx.test", dir) == :pending
    status(dir, "i.pbx.test", "fullchain.pem", X509Helper.self_signed(60))
    assert TenantCertificate.state("i.pbx.test", dir) == :issued
  end

  test "server health names a domain waiting for DNS", %{dir: dir} do
    main = Path.join(dir, "main.pem")
    File.write!(main, X509Helper.self_signed(60))
    status(dir, "w.pbx.test", "waiting", "w.pbx.test points at 203.0.113.9, not at this server")
    assert {:warning, detail} = Checks.certificate(path: main, tenants_dir: dir)
    assert detail =~ "w.pbx.test: no certificate yet, w.pbx.test points at 203.0.113.9"
  end

  test "the organization's page says what to fix", %{conn: conn, dir: dir} do
    old = Application.get_env(:qpbx, QPBX.Web.Health)
    on_exit(fn -> Application.put_env(:qpbx, QPBX.Web.Health, old) end)

    Application.put_env(
      :qpbx,
      QPBX.Web.Health,
      Keyword.put(old || [], :certificate, tenants_dir: dir)
    )

    {conn, _} = signed_in(conn, platform_admin_fixture())
    t = tenant_fixture()
    {:ok, _, html} = live(conn, ~p"/platform/tenants/#{t.id}")
    refute html =~ "certificate-waiting"

    status(
      dir,
      t.sip_domain,
      "waiting",
      "no DNS record for #{t.sip_domain}; point it at 198.51.100.7"
    )

    {:ok, _, html} = live(conn, ~p"/platform/tenants/#{t.id}")
    assert html =~ "certificate-waiting" and html =~ "point it at 198.51.100.7"
  end
end
