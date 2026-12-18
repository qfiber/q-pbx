defmodule QPBX.ProvisioningTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.{Core, Provisioning, Repo}
  alias QPBX.Core.SipCredential
  alias QPBX.Provisioning.Alcatel

  @actor {:system, "test"}
  @base "https://portal.example.test"

  setup do
    t = tenant_fixture()
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Desk"}, @actor)

    {:ok, dev, pw} =
      Core.add_device(
        scope,
        ext,
        %{label: "", kind: "desk_phone", mac: "00:0B:82:12:34:56"},
        @actor
      )

    %{scope: scope, ext: ext, dev: dev, pw: pw}
  end

  defp req(attrs),
    do:
      Map.merge(
        %{
          mac: "000b82123456",
          password: nil,
          ip: "198.51.100.7",
          user_agent: "Grandstream GRP2612G 1.0.9.78",
          base_url: @base
        },
        attrs
      )

  defp results,
    do: Repo.all(from l in Provisioning.Log, order_by: l.inserted_at, select: l.result)

  test "a device with a MAC keeps its SIP password (encrypted); one without stays HA1-only",
       %{scope: scope, ext: ext, dev: dev, pw: pw} do
    assert Repo.get!(SipCredential, dev.sip_credential_id).password == pw
    {:ok, plain, _} = Core.add_device(scope, ext, %{label: "soft", kind: "softphone"}, @actor)
    assert Repo.get!(SipCredential, plain.sip_credential_id).password == nil

    # In the table it is not readable.
    {:ok, uuid} = Ecto.UUID.dump(dev.sip_credential_id)
    %{rows: [[raw]]} = Repo.query!("select password from sip_credentials where id = $1", [uuid])
    refute raw =~ pw
  end

  test "first fetch without a password in the window, then only with the phone's own; it closes the window",
       %{dev: dev} do
    assert {:ok, xml} = Provisioning.fetch(req(%{}))
    assert xml =~ "<mac>000b82123456</mac>" and xml =~ "<P237>portal.example.test/prov</P237>"
    # Fetched without the password: the window ends within minutes, not days.
    left = DateTime.diff(Repo.reload!(dev).prov_until, DateTime.utc_now())
    assert left > 0 and left <= 600
    d = Core.provisioning_device("000b82123456")
    # The account: its login and kept password, the organization's domain over TLS, voicemail.
    for {p, v} <- [
          {"P35", "101"},
          {"P36", "101"},
          {"P34", d.password},
          {"P47", d.tenant.sip_domain <> ":5061"},
          {"P130", "2"},
          {"P32", "2"},
          {"P33", "*97"},
          {"P99", "1"},
          {"P212", "2"},
          {"P1361", d.device.prov_secret}
        ],
        do: assert(xml =~ "<#{p}>#{v}</#{p}>", "#{p} should be #{v}")

    secret = Repo.reload!(dev).prov_secret
    assert {:error, :unauthorized} = Provisioning.fetch(req(%{password: "guess"}))
    assert {:ok, _} = Provisioning.fetch(req(%{password: secret}))
    assert Repo.reload!(dev).prov_until == nil

    # The window is closed: no password, no config.
    assert {:error, :unauthorized} = Provisioning.fetch(req(%{}))
    assert results() == ~w(first_fetch wrong_password ok password_needed)
  end

  test "a window that ran out needs the password; an unknown MAC gets nothing; both logged", %{
    dev: dev
  } do
    Repo.update!(Ecto.Changeset.change(dev, prov_until: ~U[2026-01-01 00:00:00Z]))
    assert {:error, :unauthorized} = Provisioning.fetch(req(%{}))
    assert {:error, :unauthorized} = Provisioning.fetch(req(%{mac: "000b82999999"}))
    assert results() == ~w(password_needed unknown_mac)
  end

  test "a password reset reopens the window (a factory-reset phone); the phone's own fetch closes it",
       %{scope: scope, dev: dev} do
    {:ok, _} = Provisioning.fetch(req(%{password: Repo.reload!(dev).prov_secret}))
    assert Repo.reload!(dev).prov_until == nil
    assert {:error, :unauthorized} = Provisioning.fetch(req(%{}))

    # Reset to factory settings: no password; a new password lets it fetch again.
    {:ok, _, _} = Core.reset_device_password(scope, dev.id, @actor)
    assert Core.provisioning_first_fetch?(Repo.reload!(dev))
    assert {:ok, _} = Provisioning.fetch(req(%{}))

    {:ok, _} = Provisioning.fetch(req(%{password: Repo.reload!(dev).prov_secret}))
    assert Repo.reload!(dev).prov_until == nil
  end

  test "a password reset keeps the fetch password; the next config carries it",
       %{scope: scope, dev: dev} do
    before = Repo.reload!(dev)
    {:ok, _, new_pw} = Core.reset_device_password(scope, dev.id, @actor)
    after_reset = Repo.reload!(dev)

    assert after_reset.prov_secret == before.prov_secret

    assert Repo.get!(SipCredential, dev.sip_credential_id).password == new_pw
  end

  test "a device's fetches, for its own organization only", %{scope: scope, dev: dev} do
    {:ok, _} = Provisioning.fetch(req(%{}))
    assert [%{result: "first_fetch", ip: "198.51.100.7"}] = Provisioning.fetches(scope, dev.id)
    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    assert Provisioning.fetches(other, dev.id) == []
  end

  test "keys: never set, the phone keeps its own; set, all sixteen (BLF, key 1 the line, the rest none)",
       %{scope: scope, dev: dev} do
    {:ok, xml} = Provisioning.fetch(req(%{}))
    refute xml =~ "<P1363>"

    assert {:error, %Ecto.Changeset{}} =
             Core.save_device_keys(
               scope,
               dev.id,
               [%{position: 2, extension: "102"}, %{position: 2, extension: "103"}],
               @actor
             )

    # A key watches an extension: a feature code is refused.
    assert {:error, %Ecto.Changeset{}} =
             Core.save_device_keys(scope, dev.id, [%{position: 4, extension: "*8"}], @actor)

    {:ok, _} =
      Core.save_device_keys(
        scope,
        dev.id,
        [
          %{position: 2, extension: "102", label: "Reception"},
          %{position: 8, extension: "103", label: "Sales"}
        ],
        @actor
      )

    {:ok, xml} = Provisioning.fetch(req(%{}))
    # Key 1: the line; key 2: BLF on 102 (account 1); key 3: none.
    for {p, v} <- [
          {"P1363", "31"},
          {"P1364", "0"},
          {"P1365", "1"},
          {"P1366", "0"},
          {"P1468", "102"},
          {"P1467", "Reception"},
          {"P1469", ""},
          # Key 7: none; key 8: BLF on 103 (from P23804); key 16 the last.
          {"P23800", "-1"},
          {"P23804", "1"},
          {"P23805", "0"},
          {"P23806", "Sales"},
          {"P23807", "103"},
          {"P23836", "-1"},
          {"P1367", "-1"}
        ],
        do: assert(xml =~ "<#{p}>#{v}</#{p}>", "#{p} should be #{v}")

    # Saved again with the same keys (each replaces the one before).
    assert {:ok, _} =
             Core.save_device_keys(scope, dev.id, [%{position: 2, extension: "102"}], @actor)

    # Cleared in the portal: cleared on the phone.
    {:ok, _} = Core.save_device_keys(scope, dev.id, [], @actor)
    {:ok, xml} = Provisioning.fetch(req(%{}))
    assert xml =~ "<P1365>-1</P1365>" and xml =~ "<P1363>31</P1363>"
  end

  test "the organization's time zone as a POSIX rule; the phone's language left alone", %{
    dev: dev
  } do
    t = QPBX.Repo.get!(QPBX.Core.Tenant, dev.tenant_id)
    Repo.update!(Ecto.Changeset.change(t, timezone: "Europe/London", locale: "ar"))
    {:ok, xml} = Provisioning.fetch(req(%{}))

    if File.exists?("/usr/share/zoneinfo/Europe/London"),
      do: assert(xml =~ "<P64>GMT0BST,M3.5.0/01:00:00,M10.5.0/02:00:00</P64>")

    refute xml =~ "<P1362>"
  end

  test "an Alcatel SP2503G's file: the account over TLS 1.2 with SRTP, fetching here, the time zone, keys",
       %{scope: scope, dev: dev} do
    t = QPBX.Repo.get!(QPBX.Core.Tenant, dev.tenant_id)
    Repo.update!(Ecto.Changeset.change(t, timezone: "Asia/Jerusalem"))
    assert {:ok, cfg} = Provisioning.fetch(req(%{format: :alcatel}))
    d = Core.provisioning_device("000b82123456")
    pw = "$EP^%39]" <> Base.encode64(d.password)

    assert String.starts_with?(cfg, "<<VOIP CONFIG FILE>>Version:2.0002")
    assert String.ends_with?(cfg, "<<END OF FILE>>\n")

    for {k, v} <- [
          {"SIP1 Register Addr", d.tenant.sip_domain},
          {"SIP1 Register Port", "5061"},
          {"SIP1 Register User", "101"},
          {"SIP1 Register Pswd", pw},
          {"SIP1 Proxy Pswd", pw},
          {"SIP1 Register TTL", "120"},
          {"SIP1 Transport", "3"},
          {"SIP1 TLS Version", "2"},
          {"SIP1 Media Crypto", "2"},
          {"SIP1 MWI Num", "*97"},
          {"Download Server IP", @base <> "/prov"},
          {"Download Password", "$EP^%39]" <> Base.encode64(d.device.prov_secret)}
        ],
        do: assert(cfg =~ String.pad_trailing(k, 19) <> ":" <> v <> "\n", "#{k} should be #{v}")

    # Israel: UTC+2 (8 quarter hours); summer time from the Friday before the last Sunday of
    # March (the POSIX rule's Thursday at 26:00) to the last Sunday of October.
    if File.exists?("/usr/share/zoneinfo/Asia/Jerusalem") do
      for {k, v} <- [
            {"Time Zone", "8"},
            {"Time Zone Name", "UTC+2"},
            {"Enable DST", "1"},
            {"DST Start Mon", "3"},
            {"DST Start Week", "4"},
            {"DST Start Wday", "5"},
            {"DST Start Hour", "2"},
            {"DST End Mon", "10"},
            {"DST End Week", "5"},
            {"DST End Wday", "0"},
            {"DST End Hour", "2"}
          ],
          do: assert(cfg =~ String.pad_trailing(k, 19) <> ":" <> v <> "\n", "#{k} should be #{v}")
    end

    # Keys never set: the phone keeps its own.
    refute cfg =~ "Fkey"

    {:ok, _} =
      Core.save_device_keys(
        scope,
        dev.id,
        [%{position: 2, extension: "102", label: "Reception"}],
        @actor
      )

    {:ok, cfg} = Provisioning.fetch(req(%{format: :alcatel}))

    for {k, v} <- [
          {"Fkey1 Type", "2"},
          {"Fkey1 Value", "SIP1"},
          {"Fkey2 Type", "1"},
          {"Fkey2 Value", "102@1/bc102"},
          {"Fkey2 Title", "Reception"},
          {"Fkey3 Type", "0"},
          {"Fkey16 Type", "0"}
        ],
        do: assert(cfg =~ String.pad_trailing(k, 19) <> ":" <> v <> "\n", "#{k} should be #{v}")

    refute cfg =~ "Fkey17"

    # West of UTC, and a zone without summer time.
    assert {"Time Zone", "-20"} in Alcatel.time("America/New_York")
    assert {"Enable DST", "0"} in Alcatel.time("Asia/Kolkata")
    assert {"Time Zone Name", "UTC+5:30"} in Alcatel.time("Asia/Kolkata")
  end

  test "file names: the brand and MAC; one name several brands ask for by User-Agent; others none" do
    assert {:ok, :grandstream, "000B82123456"} = Provisioning.file("cfg000B82123456.xml", nil)
    assert {:ok, :alcatel, "000b82123456"} = Provisioning.file("000b82123456.cfg", "anything")
    assert :error = Provisioning.file("000b82123456.cfg.bak", nil)
    assert :error = Provisioning.file("cfg000b8212345.xml", nil)
    assert :error = Provisioning.file("../cfg000b82123456.xml", nil)
    assert Provisioning.content_type(:alcatel) == "text/plain"
    assert Provisioning.content_type(:grandstream) == "text/xml"
  end
end
