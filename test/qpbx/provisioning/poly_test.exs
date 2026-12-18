defmodule QPBX.Provisioning.PolyTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.{Core, Provisioning, Repo}
  alias QPBX.Provisioning.{Poly, PosixTz}

  @actor {:system, "test"}
  @ua "FileTransport PolycomVVX-VVX_450-UA/6.4.6.2685 Type/Application"
  @mac "0004f2123456"

  setup do
    t = tenant_fixture()
    Repo.update!(Ecto.Changeset.change(t, timezone: "Europe/London", locale: "en"))
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Front & desk"}, @actor)

    {:ok, dev, pw} =
      Core.add_device(
        scope,
        ext,
        %{label: "", kind: "desk_phone", mac: "00:04:F2:12:34:56", model: "Polycom VVX 450"},
        @actor
      )

    %{t: t, scope: scope, dev: dev, pw: pw}
  end

  defp fetch(file, ua \\ @ua) do
    {:ok, :poly, @mac} = Provisioning.file(file, ua)

    {:ok, body} =
      Provisioning.fetch(%{
        format: :poly,
        file: file,
        mac: @mac,
        password: nil,
        ip: nil,
        user_agent: ua,
        base_url: "https://portal.example.test"
      })

    body
  end

  defp attrs(xml),
    do:
      Map.new(Regex.scan(~r/ ([\w.]+)="([^"]*)"/, xml, capture: :all_but_first), &List.to_tuple/1)

  test "file names: the master <mac>.cfg Poly's when a Poly asks; its own files whoever asks" do
    assert {:ok, :poly, @mac} = Provisioning.file("#{@mac}.cfg", @ua)

    assert {:ok, :poly, _} =
             Provisioning.file("#{@mac}.cfg", "FileTransport PolyEdge-Edge_E450-UA/8.3.1")

    assert {:ok, :alcatel, _} = Provisioning.file("#{@mac}.cfg", nil)
    assert {:ok, :poly, @mac} = Provisioning.file("#{@mac}-qpbx.cfg", nil)
    assert {:ok, :poly, @mac} = Provisioning.file("#{@mac}-directory.xml", nil)
    # The phone's own uploads are not served.
    assert Provisioning.file("#{@mac}-phone.cfg", @ua) == :error
    # The shared directory names no phone: no device has that MAC.
    {:ok, :poly, mac} = Provisioning.file("000000000000-directory.xml", @ua)

    assert {:error, :not_found} =
             Provisioning.fetch(%{
               format: :poly,
               file: "000000000000-directory.xml",
               mac: mac,
               password: nil,
               ip: nil,
               user_agent: @ua,
               base_url: ""
             })
  end

  test "the master file names the settings file and the directory's place" do
    xml = fetch("#{@mac}.cfg")

    assert xml =~
             ~s(<APPLICATION APP_FILE_PATH="sip.ld" CONFIG_FILES="[PHONE_MAC_ADDRESS]-qpbx.cfg" CONTACTS_DIRECTORY="https://portal.example.test/prov"/>)
  end

  test "the settings: the account over TLS with SRTP, voicemail, fetching here, time, language",
       %{t: t, dev: dev, pw: pw} do
    xml = fetch("#{@mac}-qpbx.cfg")

    assert String.starts_with?(
             xml,
             ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<polycomConfig)
           )

    a = attrs(xml)
    domain = t.sip_domain

    assert %{
             "reg.1.address" => "101@" <> ^domain,
             "reg.1.label" => "Front &amp; desk",
             "reg.1.auth.userId" => "101",
             "reg.1.server.1.address" => ^domain,
             "reg.1.server.1.port" => "5061",
             "reg.1.server.1.transport" => "TLS",
             "reg.1.server.1.expires" => "120",
             "reg.1.srtp.offer" => "1",
             "reg.1.srtp.require" => "0",
             "nat.keepalive.interval" => "20",
             "msg.mwi.1.callBackMode" => "contact",
             "msg.mwi.1.callBack" => "*97",
             "device.set" => "1",
             "device.prov.serverType" => "HTTPS",
             "device.prov.serverName" => "https://portal.example.test/prov",
             "device.prov.password.set" => "1",
             "prov.polling.period" => "86400",
             "lcl.ml.lang" => "English_United_States",
             # London: UTC, summer time from the last Sunday of March at 1 to the last of October at 2.
             "tcpIpApp.sntp.gmtOffset" => "0",
             "tcpIpApp.sntp.daylightSavings.enable" => "1",
             "tcpIpApp.sntp.daylightSavings.start.month" => "3",
             "tcpIpApp.sntp.daylightSavings.start.dayOfWeek" => "1",
             "tcpIpApp.sntp.daylightSavings.start.dayOfWeek.lastInMonth" => "1",
             "tcpIpApp.sntp.daylightSavings.start.time" => "1",
             "tcpIpApp.sntp.daylightSavings.stop.month" => "10",
             "tcpIpApp.sntp.daylightSavings.stop.time" => "2"
           } = a

    assert a["reg.1.auth.password"] == pw
    assert a["device.prov.password"] == Repo.reload!(dev).prov_secret
    refute Map.has_key?(a, "reg.1.server.2.address")
    refute xml =~ "lineKey"
  end

  test "keys: in order, busy lamps from the resource list, as many as each model has",
       %{scope: scope, dev: dev} do
    {:ok, _} =
      Core.save_device_keys(
        scope,
        dev.id,
        [
          %{position: 3, extension: "101", label: "Me"},
          %{position: 5, extension: "101", label: "Again"}
        ],
        @actor
      )

    a = attrs(fetch("#{@mac}-qpbx.cfg"))

    assert %{
             "lineKey.reassignment.enabled" => "1",
             "lineKey.1.category" => "line",
             "lineKey.1.index" => "1",
             "lineKey.2.category" => "unassigned",
             "lineKey.3.category" => "BLF",
             "lineKey.5.category" => "BLF",
             "attendant.resourceList.1.address" => "101",
             "attendant.resourceList.1.label" => "Me",
             "attendant.resourceList.2.label" => "Again",
             "attendant.resourceList.1.type" => "normal",
             "lineKey.12.category" => "unassigned"
           } = a

    refute Map.has_key?(a, "lineKey.13.category")

    for {model, n} <- [
          {"VVX 150", 2},
          {"VVX201", 2},
          {"VVX_250", 4},
          {"VVX 301", 6},
          {"VVX311", 6},
          {"VVX 350", 6},
          {"VVX 401", 12},
          {"VVX 411", 12},
          {"VVX 450", 12},
          {"VVX 501", 12},
          {"VVX 601", 16},
          {"Edge E100", 8},
          {"Edge E220", 16},
          {"Edge E450", 16},
          {"Edge E550", 16},
          {nil, 16}
        ],
        do: assert(Poly.key_count(model) == n, model || "no model")
  end

  test "the directory: the company phonebook, an item per number", %{scope: scope} do
    {:ok, _} =
      Core.create_contact(
        scope,
        %{name: "Dana", numbers: ["+972501234567", "+97235551234"]},
        @actor
      )

    xml = fetch("#{@mac}-directory.xml")
    assert xml =~ "<directory>\n<item_list>\n"
    assert xml =~ "<item><fn>Dana</fn><ct>0501234567</ct></item>"
    assert xml =~ "<item><fn>Dana</fn><ct>035551234</ct></item>"
    assert xml =~ "<item><fn>Front &amp; desk</fn><ct>101</ct></item>"
  end

  test "a fourth Friday; zones without summer time" do
    t = Poly.time("IST-2IDT,M3.4.5/02:00:00,M10.5.0/02:00:00")
    assert {"tcpIpApp.sntp.gmtOffset", 7200} in t
    assert {"tcpIpApp.sntp.daylightSavings.start.date", 22} in t
    assert {"tcpIpApp.sntp.daylightSavings.start.dayOfWeek", 6} in t
    assert {"tcpIpApp.sntp.daylightSavings.start.dayOfWeek.lastInMonth", "0"} in t

    assert {"tcpIpApp.sntp.daylightSavings.enable", "0"} in Poly.time(
             PosixTz.rule("Asia/Kolkata")
           )

    assert {"tcpIpApp.sntp.gmtOffset", 19_800} in Poly.time(PosixTz.rule("Asia/Kolkata"))
  end
end
