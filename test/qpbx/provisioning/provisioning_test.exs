defmodule QPBX.ProvisioningTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.{Core, Provisioning, Repo}
  alias QPBX.Core.SipCredential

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
    d = Core.provisioning_device("000b82123456")
    # The account: its login and kept password, the organization's domain over TLS, voicemail.
    for {p, v} <- [
          {"P35", "101"},
          {"P36", "101"},
          {"P34", d.password},
          {"P47", d.tenant.sip_domain <> ":5061"},
          {"P130", "2"},
          {"P32", "5"},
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
    assert {:error, :not_found} = Provisioning.fetch(req(%{mac: "000b82999999"}))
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

  test "the organization's time zone as a POSIX rule; its language", %{dev: dev} do
    t = QPBX.Repo.get!(QPBX.Core.Tenant, dev.tenant_id)
    Repo.update!(Ecto.Changeset.change(t, timezone: "Europe/London", locale: "ar"))
    {:ok, xml} = Provisioning.fetch(req(%{}))

    if File.exists?("/usr/share/zoneinfo/Europe/London"),
      do: assert(xml =~ "<P64>GMT0BST,M3.5.0/01:00:00,M10.5.0/02:00:00</P64>")

    assert xml =~ "<P1362>ar</P1362>"
  end
end
