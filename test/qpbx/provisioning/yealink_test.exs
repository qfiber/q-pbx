defmodule QPBX.Provisioning.YealinkTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.{Core, Provisioning, Repo}
  alias QPBX.Provisioning.{PosixTz, Yealink}

  @actor {:system, "test"}
  @base "https://portal.example.test"
  @ua "Yealink SIP-T46U 108.86.0.20 80:5e:c0:12:34:56"

  setup do
    t = tenant_fixture()
    Repo.update!(Ecto.Changeset.change(t, timezone: "Asia/Jerusalem", locale: "en"))
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Front desk"}, @actor)
    {:ok, ext2} = Core.create_extension(scope, %{number: "102", name: "Back office"}, @actor)
    %{t: t, scope: scope, ext: ext, ext2: ext2}
  end

  defp phone(scope, ext, attrs) do
    {:ok, dev, pw} =
      Core.add_device(
        scope,
        ext,
        Map.merge(%{label: "", kind: "desk_phone", mac: "80:5E:C0:12:34:56"}, attrs),
        @actor
      )

    {dev, pw}
  end

  defp fetch(mac \\ "805ec0123456") do
    {:ok, :yealink, ^mac} = Provisioning.file("#{mac}.cfg", @ua)

    {:ok, cfg} =
      Provisioning.fetch(%{
        format: :yealink,
        mac: mac,
        password: nil,
        ip: "198.51.100.7",
        user_agent: @ua,
        base_url: @base
      })

    lines = cfg |> String.split("\n", trim: true)
    {cfg, Map.new(tl(lines), &List.to_tuple(String.split(&1, " = ", parts: 2)))}
  end

  test "<mac>.cfg: Yealink's when a Yealink asks, Alcatel's otherwise; its common files none" do
    assert {:ok, :yealink, "805ec0123456"} = Provisioning.file("805ec0123456.cfg", @ua)
    assert {:ok, :alcatel, _} = Provisioning.file("805ec0123456.cfg", "Alcatel SP2503G")
    assert Provisioning.file("y000000000108.cfg", @ua) == :error
  end

  test "a desk phone: the account over TLS with SRTP, fetching here, the phonebook, the time",
       %{scope: scope, ext: ext} do
    {dev, pw} = phone(scope, ext, %{model: "Yealink T46U"})
    {cfg, s} = fetch()
    assert String.starts_with?(cfg, "#!version:1.0.0.1\n")

    assert %{
             "account.1.enable" => "1",
             "account.1.label" => "Front desk",
             "account.1.user_name" => "101",
             "account.1.auth_name" => "101",
             "account.1.sip_server.1.port" => "5061",
             "account.1.sip_server.1.transport_type" => "2",
             "account.1.sip_server.1.expires" => "120",
             "account.1.srtp_encryption" => "1",
             "account.1.outbound_proxy_enable" => "0",
             "voice_mail.number.1" => "*97",
             "static.auto_provision.server.url" => "https://portal.example.test/prov/",
             "static.auto_provision.server.username" => "phone",
             "remote_phonebook.data.1.url" =>
               "https://portal.example.test/prov/pb/805ec0123456/yealink.xml",
             "features.remote_phonebook.flash_time" => "3600",
             "lang.gui" => "English",
             "local_time.time_zone" => "+2",
             "local_time.summer_time" => "1",
             "local_time.dst_time_type" => "1",
             "local_time.end_time" => "10/5/7/2:00"
           } = s

    assert s["account.1.password"] == pw
    secret = Repo.reload!(dev).prov_secret
    assert s["static.auto_provision.server.password"] == secret
    assert s["remote_phonebook.data.1.password"] == secret
    # Israel's summer time starts on the Friday before the last Sunday of March.
    assert s["local_time.start_time"] =~ ~r{\A3/4/5/2:00\z}
    # Keys never set: the phone keeps its own.
    refute cfg =~ "linekey."
  end

  test "keys: as many as each model family has, at most sixteen", %{scope: scope, ext: ext} do
    {dev, _} = phone(scope, ext, %{model: "T31P"})

    {:ok, _} =
      Core.save_device_keys(
        scope,
        dev.id,
        [%{position: 2, extension: "102", label: "Back"}, %{position: 16, extension: "102"}],
        @actor
      )

    {_, s} = fetch()
    assert %{"linekey.1.type" => "15", "linekey.1.line" => "1"} = s

    assert %{"linekey.2.type" => "16", "linekey.2.value" => "102", "linekey.2.label" => "Back"} =
             s

    refute Map.has_key?(s, "linekey.3.type")

    for {model, n} <- [
          {"T31G", 2},
          {"SIP-T33G", 12},
          {"T42U", 15},
          {"T43U", 21},
          {"T53W", 21},
          {"T46U", 27},
          {"T54W", 27},
          {"T48U", 29},
          {"T57W", 29},
          {"Some new model", 16},
          {nil, 16}
        ],
        do: assert(Yealink.key_count(model) == min(n, 16), model || "no model")

    Repo.update!(Ecto.Changeset.change(Repo.reload!(dev), model: "Yealink T57W"))
    {_, s} = fetch()
    assert s["linekey.16.type"] == "16" and s["linekey.15.type"] == "0"
    refute Map.has_key?(s, "linekey.17.type")
  end

  test "a DECT base: an account for each handset on its MAC, the others off",
       %{scope: scope, ext: ext, ext2: ext2} do
    phone(scope, ext, %{label: "h1", model: "W70B", port: 1, mac: "805ec0aaaaaa"})
    phone(scope, ext2, %{label: "h3", model: "W70B", port: 3, mac: "805ec0aaaaaa"})
    {cfg, s} = fetch("805ec0aaaaaa")

    assert %{
             "account.1.user_name" => "101-h1",
             "handset.1.incoming_lines" => "1",
             "handset.1.dial_out_default_line" => "1",
             "account.2.enable" => "0",
             "account.3.user_name" => "102-h3",
             "account.3.label" => "Back office",
             "handset.3.dial_out_lines" => "3",
             "voice_mail.number.3" => "*97",
             "account.10.enable" => "0"
           } = s

    refute cfg =~ "linekey."
  end

  test "the phonebook in Yealink's format, only with the phone's password", %{
    scope: scope,
    ext: ext
  } do
    {dev, _} = phone(scope, ext, %{})

    {:ok, _} =
      Core.create_contact(
        scope,
        %{name: "Dana \"D\" & Co", numbers: ["+972501234567", "+97235551234"]},
        @actor
      )

    req = %{mac: "805ec0123456", file: "yealink.xml", password: Repo.reload!(dev).prov_secret}
    assert {:ok, xml} = Provisioning.phonebook(req)
    assert xml =~ "<YealinkIPPhoneDirectory>"

    assert xml =~
             "<DirectoryEntry><Name>Dana &quot;D&quot; &amp; Co</Name><Telephone>0501234567</Telephone><Telephone>035551234</Telephone></DirectoryEntry>"

    assert xml =~ "<Name>Front desk</Name><Telephone>101</Telephone>"
    assert {:error, :unauthorized} = Provisioning.phonebook(%{req | password: "wrong"})
    assert {:error, :not_found} = Provisioning.phonebook(%{req | file: "other.xml"})
  end

  test "the time for zones without summer time and with half hours" do
    assert Yealink.time(PosixTz.rule("Asia/Kolkata")) == [
             {"local_time.time_zone", "+5:30"},
             {"local_time.summer_time", "0"}
           ]

    assert {"local_time.time_zone", "-5"} in Yealink.time(PosixTz.rule("America/New_York"))

    assert Yealink.time(nil) == []
  end
end
