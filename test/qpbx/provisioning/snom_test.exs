defmodule QPBX.Provisioning.SnomTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.{Core, Provisioning, Repo}
  alias QPBX.Provisioning.Snom

  @actor {:system, "test"}
  @base "https://portal.example.test"
  @ua "Mozilla/4.0 (compatible; snomD785-SIP 10.1.33.33 2010.12-00004-g9ba52f5 000413922D24 SXM:0 UXM:0)"
  @base_ua "Mozilla/69.0 (compatible; Snom M700 4.50.0005 000413654321)"

  setup do
    t = tenant_fixture()
    Repo.update!(Ecto.Changeset.change(t, timezone: "Asia/Jerusalem"))
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Front & desk"}, @actor)
    {:ok, ext2} = Core.create_extension(scope, %{number: "102", name: "Back office"}, @actor)
    %{t: t, scope: scope, ext: ext, ext2: ext2}
  end

  defp phone(scope, ext, attrs) do
    {:ok, dev, pw} =
      Core.add_device(
        scope,
        ext,
        Map.merge(
          %{label: "", kind: "desk_phone", mac: "00:04:13:92:2D:24", model: "D785"},
          attrs
        ),
        @actor
      )

    {dev, pw}
  end

  defp fetch(name, ua) do
    {:ok, :snom, mac} = Provisioning.file(name, ua)

    {:ok, xml} =
      Provisioning.fetch(%{
        format: :snom,
        file: name,
        mac: String.downcase(mac),
        password: nil,
        ip: nil,
        user_agent: ua,
        base_url: @base
      })

    settings =
      ~r/<(\w+)(?: idx="(\d+)")? perm="R">([^<]*)</
      |> Regex.scan(xml, capture: :all_but_first)
      |> Map.new(fn
        [k, "", v] -> {k, v}
        [k, i, v] -> {"#{k}.#{i}", v}
      end)

    {xml, settings}
  end

  test "file names: snom<model>-<MAC>.htm and <MAC>.xml; a lower case <mac>.xml by the User-Agent" do
    assert {:ok, :snom, "000413922D24"} = Provisioning.file("snomD785-000413922D24.htm", @ua)
    assert {:ok, :snom, "000413922D24"} = Provisioning.file("snomD785-000413922D24.htm", nil)
    assert {:ok, :snom, "000413922D24"} = Provisioning.file("000413922D24.xml", nil)
    assert {:ok, :snom, _} = Provisioning.file("000413922d24.xml", @ua)
    assert {:ok, :cisco, _} = Provisioning.file("000413922d24.xml", "Cisco-CP-8851-3PCC/11.3.7")
    assert Provisioning.file("snomD785.htm", @ua) == :error
  end

  test "a desk phone: identity 1 over TLS with SRTP, voicemail, the directory, fetching, time",
       %{t: t, scope: scope, ext: ext} do
    {dev, pw} = phone(scope, ext, %{})
    {xml, s} = fetch("snomD785-000413922D24.htm", @ua)
    assert xml =~ ~s(<settings>\n<phone-settings e="2">\n)
    secret = Repo.reload!(dev).prov_secret
    host = t.sip_domain
    outbound = host <> ":5061;transport=tls"

    assert %{
             "user_active.1" => "on",
             "user_realname.1" => "Front &amp; desk",
             "user_name.1" => "101",
             "user_pname.1" => "101",
             "user_host.1" => ^host,
             "user_outbound.1" => ^outbound,
             "user_expiry.1" => "120",
             "user_srtp.1" => "on",
             "user_savp.1" => "optional",
             "keepalive_interval.1" => "20",
             "user_mailbox.1" => "*97",
             "extdir_url.1" => "https://portal.example.test/prov/pb/000413922d24/snom.xml",
             "extdir_user.1" => "phone",
             "timezone" => "ISR+2",
             "setting_server" => "https://portal.example.test/prov/{mac}.xml",
             "http_client_user" => "phone",
             "update_policy" => "settings_only",
             "prov_polling_period" => "86400"
           } = s

    assert s["user_pass.1"] == pw
    assert s["extdir_password.1"] == secret and s["http_client_pass"] == secret
    refute xml =~ "<functionKeys"
  end

  test "keys: the line, a busy lamp with the pickup code and its label, as many as each model has",
       %{scope: scope, ext: ext} do
    {dev, _} = phone(scope, ext, %{model: "Snom D717"})

    {:ok, _} =
      Core.save_device_keys(
        scope,
        dev.id,
        [%{position: 2, extension: "102", label: "Back"}],
        @actor
      )

    {xml, _} = fetch("000413922D24.xml", @ua)
    assert xml =~ ~s(<fkey idx="0" context="active" label="" perm="R">line</fkey>)
    assert xml =~ ~s(<fkey idx="1" context="active" label="Back" perm="R">blf 102|**</fkey>)
    assert xml =~ ~s(<fkey idx="2" context="active" label="" perm="R">none</fkey>)
    refute xml =~ ~s(idx="3" context)

    for {model, n} <- [
          {"D120", 2},
          {"D140", 2},
          {"D150", 2},
          {"D315", 5},
          {"D712", 5},
          {"D713", 4},
          {"D717", 3},
          {"D375", 12},
          {"D385", 16},
          {"D785", 16},
          {"D865", 16},
          {nil, 16}
        ],
        do: assert(Snom.key_count(model) == n, model || "no model")
  end

  test "a DECT base: server 1 over TLS, an extension per handset on its slot, the others off",
       %{t: t, scope: scope, ext: ext, ext2: ext2} do
    mac = "00:04:13:65:43:21"
    phone(scope, ext, %{label: "h1", model: "M700", port: 1, mac: mac})
    phone(scope, ext2, %{label: "h3", model: "M700", port: 3, mac: mac})
    {xml, s} = fetch("snomM700-000413654321.htm", @base_ua)
    host = t.sip_domain
    outbound = host <> ":5061"

    assert %{
             "user_host.1" => ^host,
             "user_outbound.1" => ^outbound,
             "srv_sip_transport.1" => "tls",
             "user_srtp.1" => "on",
             "srv_srtp_auth.1" => "on",
             "user_name.1" => "101-h1",
             "subscr_sip_hs_idx.1" => "1",
             "subscr_sip_ua_data_server_id.1" => "1",
             "user_mailnumber.1" => "*97",
             "user_active.2" => "off",
             "user_name.3" => "102-h3",
             "user_realname.3" => "Back office",
             "subscr_sip_hs_idx.3" => "3",
             "user_active.10" => "off",
             "timezone" => "ISR+2"
           } = s

    refute xml =~ "<functionKeys" or xml =~ "extdir_url"
  end

  test "the directory in Snom's tbook, with the phone's password", %{scope: scope, ext: ext} do
    {dev, _} = phone(scope, ext, %{})
    {:ok, _} = Core.create_contact(scope, %{name: "Dana", numbers: ["+972501234567"]}, @actor)
    req = %{mac: "000413922d24", file: "snom.xml", password: Repo.reload!(dev).prov_secret}
    assert {:ok, xml} = Provisioning.phonebook(req)
    assert xml =~ ~s(<tbook e="2" version="2.0" complete="true">)
    assert xml =~ ~s(<first_name>Dana</first_name>)
    assert xml =~ ~s(<number no="0501234567" type="business" outgoing_id="0"/>)
    assert xml =~ ~s(<first_name>Front &amp; desk</first_name>)
    assert xml =~ ~s(<number no="101" type="extension" outgoing_id="0"/>)
  end

  test "time zone codes; a zone Snom has none for gets none" do
    assert Snom.timezone("Europe/London") == "GBR-0"
    assert Snom.timezone("America/New_York") == "USA-5"
    assert Snom.timezone("Asia/Kolkata") == "IND+5.5"
    assert Snom.timezone("Mars/Base") == nil
  end
end
