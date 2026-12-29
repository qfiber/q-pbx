defmodule QPBX.ReleaseTest do
  use QPBX.DataCase, async: false
  import ExUnit.CaptureIO
  import QPBX.Fixtures

  test "create_platform_admin prints a working setup link and audits it" do
    out = capture_io(fn -> QPBX.Release.create_platform_admin("ops@x.test", "Ops") end)
    token = out |> String.trim() |> String.split("/setup/") |> List.last()

    assert {:ok, %QPBX.Core.PlatformAdmin{email: "ops@x.test"}} =
             QPBX.Core.account_from_setup_token(token)

    assert Enum.any?(QPBX.Core.list_audit_logs(), &(&1.action == "account.setup_link_issued"))
  end

  test "first_platform_admin creates once; a run again issues no link" do
    out = capture_io(fn -> QPBX.Release.first_platform_admin("first@x.test", "First") end)
    assert out =~ "/setup/"
    issued = Enum.count(QPBX.Core.list_audit_logs(), &(&1.action == "account.setup_link_issued"))

    assert capture_io(fn -> QPBX.Release.first_platform_admin("first@x.test", "First") end) ==
             "exists\n"

    assert Enum.count(QPBX.Core.list_audit_logs(), &(&1.action == "account.setup_link_issued")) ==
             issued
  end

  test "first_platform_admin makes the cell's own beside a directory's of the same email" do
    {:ok, _, _, _} =
      QPBX.Core.enter(
        %{
          pass: Ecto.UUID.generate(),
          kind: "platform_admin",
          id: Ecto.UUID.generate(),
          email: "first@x.test",
          name: "First",
          locale: "en"
        },
        %{}
      )

    assert capture_io(fn -> QPBX.Release.first_platform_admin("first@x.test", "First") end) =~
             "/setup/"

    assert QPBX.Core.find_account_by_email("first@x.test").from_directory == false
  end

  test "setup_link prints a link for an existing tenant user" do
    user = user_fixture()
    out = capture_io(fn -> QPBX.Release.setup_link(user.email) end)
    assert out =~ "/setup/"
  end

  test "setup_link and reset_two_factor know a reseller's admin" do
    {_, admin} = reseller_admin_fixture()
    assert capture_io(fn -> QPBX.Release.setup_link(admin.email) end) =~ "/setup/"

    assert capture_io(fn -> QPBX.Release.reset_two_factor(admin.email) end) =~
             "two-factor removed"
  end

  test "reset_two_factor removes the app and recovery codes, audited" do
    {admin, _} = platform_admin_fixture() |> totp_enabled()
    out = capture_io(fn -> QPBX.Release.reset_two_factor(admin.email) end)
    assert out =~ "two-factor removed"
    reloaded = QPBX.Core.get_platform_admin(admin.id)
    assert reloaded.totp_secret == nil and reloaded.recovery_codes == []
    assert Enum.any?(QPBX.Core.list_audit_logs(), &(&1.action == "account.totp_reset"))
  end

  test "unblock_sign_in lifts a block, audited" do
    ip = {203, 0, 113, 9}
    for _ <- 1..QPBX.Core.platform_limits().login_failures, do: QPBX.Core.login_failed(ip)
    assert {:blocked, _} = QPBX.Core.login_check(ip)
    assert capture_io(fn -> QPBX.Release.unblock_sign_in("203.0.113.9") end) =~ "unblocked"
    assert QPBX.Core.login_check(ip) == :ok
    assert Enum.any?(QPBX.Core.list_audit_logs(), &(&1.action == "login.unblocked"))
  end

  test "seed_management_ips adds entries once" do
    QPBX.FakeHelper.reset()
    out = capture_io(fn -> QPBX.Release.seed_management_ips(["198.51.100.0/24"]) end)
    assert out =~ "added 198.51.100.0/24"
    _ = QPBX.Firewall.sync_status()
    out = capture_io(fn -> QPBX.Release.seed_management_ips(["203.0.113.1"]) end)
    assert out =~ "already present"
    assert [%{cidr: "198.51.100.0/24", scope: "ssh"} = e] = QPBX.Firewall.list_entries()
    # SSH only: no HTTPS, admin pages or sign-in limits exemption comes with it.
    assert QPBX.Firewall.Entry.management?(e)
    refute QPBX.Firewall.allowlisted?({198, 51, 100, 1}, "https")
    refute QPBX.Firewall.allowlisted?({198, 51, 100, 1}, "login")
    # It still guards against removing the last management entry.
    assert {:error, :last_management_entry} = QPBX.Firewall.delete_entry(e, {:system, "t"})
  end

  test "list_sip_domains prints every tenant domain" do
    t = tenant_fixture(slug: "listme")
    assert capture_io(fn -> QPBX.Release.list_sip_domains() end) =~ t.sip_domain
  end

  test "revoke_sessions ends every session of an account" do
    user = user_fixture()
    QPBX.Core.create_session(user)
    QPBX.Core.create_session(user)
    assert capture_io(fn -> QPBX.Release.revoke_sessions(user.email) end) =~ "ended 2 sessions"
    assert QPBX.Core.list_sessions(user) == []
  end

  test "auto updates: set by the installer, printed for the upgrade timer; a bad value fails" do
    QPBX.Release.set_auto_update("security", 4)
    assert capture_io(fn -> QPBX.Release.auto_update() end) == "security 4\n"

    assert {:error, cs} =
             QPBX.Core.update_platform_settings(%{auto_update: "sometimes"}, {:system, "t"})

    assert cs.errors[:auto_update]
  end

  test "upgrade alerts: a failed upgrade and a new release raise; a passed upgrade resolves them" do
    scope = QPBX.Core.scope_for(platform_admin_fixture())
    QPBX.Release.upgrade_alert("upgrade_failed", "v0.2.0", "the portal did not answer")
    QPBX.Release.upgrade_alert("release_available", "v0.2.0", "qpbx upgrade installs it")
    open = QPBX.Notify.list_alerts(scope, %{"state" => "open"})
    assert Enum.map(open, & &1.kind) |> Enum.sort() == ["release_available", "upgrade_failed"]
    assert Enum.find(open, &(&1.kind == "upgrade_failed")).severity == "critical"
    QPBX.Release.upgrade_done("v0.2.0")
    assert QPBX.Notify.list_alerts(scope, %{"state" => "open"}) == []
  end

  test "check_migrations passes when every migration is applied" do
    assert QPBX.Release.check_migrations() in [nil, :ok]
  end

  test "first settings: a new server's country and time zone, once" do
    import Ecto.Query
    platform = %QPBX.Core.Scope{kind: :platform}
    first = fn c, tz -> capture_io(fn -> QPBX.Release.first_settings(c, tz) end) end
    QPBX.Repo.delete_all(from r in QPBX.Core.NumberRule, where: is_nil(r.tenant_id))

    assert first.("", "") == ""
    assert first.("XX", "") =~ "set it in the portal"
    assert QPBX.Core.number_rule(platform).country_code == nil

    assert first.("GB", "Europe/London") =~ "set country GB"
    assert QPBX.Core.number_rule(platform).country_code == "44"
    assert QPBX.Core.platform_settings().default_timezone == "Europe/London"

    # Run again by every later playbook: what is set stays.
    assert first.("355", "Europe/Tirane") == ""
    assert QPBX.Core.number_rule(platform).country_code == "44"
  end

  test "an import into a tenant that does not exist says so and returns an error" do
    out =
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        assert {:error, :no_tenant} = QPBX.Release.freepbx_import("no-such", "/nowhere.tar.gz")
        assert {:error, :no_tenant} = QPBX.Release.fusionpbx_import("no-such", "/nowhere.tar.gz")
        assert {:error, :no_tenant} = QPBX.Release.threecx_import("no-such", "/nowhere.zip")
      end)

    assert out =~ "no tenant no-such"
  end
end
