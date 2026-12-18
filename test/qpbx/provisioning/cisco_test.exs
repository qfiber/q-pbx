defmodule QPBX.Provisioning.CiscoTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.{Core, Provisioning, Repo}
  alias QPBX.Provisioning.{Cisco, PosixTz}

  @actor {:system, "test"}
  @ua "Cisco-CP-8851-3PCC/11.3.7 (00562b043615)"
  @mac "00562b043615"

  setup do
    t = tenant_fixture()
    Repo.update!(Ecto.Changeset.change(t, timezone: "Europe/London"))
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Front & desk"}, @actor)

    {:ok, dev, pw} =
      Core.add_device(
        scope,
        ext,
        %{label: "", kind: "desk_phone", mac: "00:56:2B:04:36:15", model: "Cisco CP-8851-3PCC"},
        @actor
      )

    %{t: t, scope: scope, dev: dev, pw: pw}
  end

  defp fetch do
    {:ok, :cisco, @mac} = Provisioning.file("#{@mac}.xml", @ua)

    {:ok, xml} =
      Provisioning.fetch(%{
        format: :cisco,
        file: "#{@mac}.xml",
        mac: @mac,
        password: nil,
        ip: nil,
        user_agent: @ua,
        base_url: "https://portal.example.test"
      })

    {xml,
     Map.new(
       Regex.scan(~r/<(\w+) ua="na">([^<]*)</, xml, capture: :all_but_first),
       &List.to_tuple/1
     )}
  end

  test "<mac>.xml is Cisco's, whoever asks; Grandstream's cfg<mac>.xml stays its own" do
    assert {:ok, :cisco, @mac} = Provisioning.file("#{@mac}.xml", @ua)
    assert {:ok, :cisco, @mac} = Provisioning.file("#{@mac}.xml", nil)
    assert {:ok, :grandstream, @mac} = Provisioning.file("cfg#{@mac}.xml", @ua)
  end

  test "line 1 over TLS with SRTP, voicemail, the directory, fetching with its own password, time",
       %{t: t, dev: dev, pw: pw} do
    {xml, s} = fetch()
    assert xml =~ "<flat-profile>\n" and String.ends_with?(xml, "</flat-profile>\n")
    proxy = t.sip_domain <> ":5061"
    secret = Repo.reload!(dev).prov_secret

    assert %{
             "Line_Enable_1_" => "Yes",
             "Display_Name_1_" => "Front &amp; desk",
             "User_ID_1_" => "101",
             "Auth_ID_1_" => "101",
             "Proxy_1_" => ^proxy,
             "SIP_Transport_1_" => "TLS",
             "Register_Expires_1_" => "120",
             "Secure_Call_Option_1_" => "Optional",
             "NAT_Keep_Alive_Enable_1_" => "Yes",
             "Outbound_Proxy_1_" => "",
             "Voice_Mail_Number" => "*97",
             "XML_Directory_Service_URL" =>
               "https://portal.example.test/prov/pb/00562b043615/cisco.xml",
             "XML_User_Name" => "phone",
             "Resync_Periodic" => "86400",
             "Resync_From_SIP" => "Yes",
             "Time_Zone" => "GMT+00:00",
             "Daylight_Saving_Time_Enable" => "Yes",
             "Daylight_Saving_Time_Rule" => "start=3/-1/7/1;end=10/-1/7/2;save=1"
           } = s

    assert s["Password_1_"] == pw
    assert s["XML_Password"] == secret

    assert s["Profile_Rule"] ==
             "[--uid phone --pwd #{secret}]https://portal.example.test/prov/$MA.xml"

    refute xml =~ "Extension_1_"
  end

  test "keys: the line, busy lamps as extended functions, as many as each series has",
       %{scope: scope, dev: dev} do
    {:ok, _} =
      Core.save_device_keys(
        scope,
        dev.id,
        [%{position: 2, extension: "101", label: "Me; again"}],
        @actor
      )

    {_, s} = fetch()

    assert %{
             "Extension_1_" => "1",
             "Extension_2_" => "Disabled",
             "Short_Name_2_" => "Me; again",
             "Extended_Function_2_" => "fnc=blf+sd;sub=101@$PROXY;nme=Me  again",
             "Extension_3_" => "Disabled",
             "Extended_Function_3_" => "",
             "Extension_10_" => "Disabled"
           } = s

    refute Map.has_key?(s, "Extension_11_")

    for {model, n} <- [
          {"CP-6821-3PCC", 2},
          {"6841", 4},
          {"6851", 4},
          {"6861", 4},
          {"6871", 6},
          {"7811", 0},
          {"7821", 2},
          {"7832", 0},
          {"7841", 4},
          {"7861", 16},
          {"8811", 10},
          {"8845", 10},
          {"8865", 10},
          {"9841", 4},
          {"9851", 6},
          {"9861", 10},
          {"9871", 16},
          {nil, 16}
        ],
        do: assert(Cisco.key_count(model) == n, model || "no model")
  end

  test "the directory in Cisco's format, an entry per number, with the phone's password",
       %{scope: scope, dev: dev} do
    {:ok, _} = Core.create_contact(scope, %{name: "Dana", numbers: ["+972501234567"]}, @actor)
    req = %{mac: @mac, file: "cisco.xml", password: Repo.reload!(dev).prov_secret}
    assert {:ok, xml} = Provisioning.phonebook(req)
    assert xml =~ "<CiscoIPPhoneDirectory>"

    assert xml =~
             "<DirectoryEntry><Name>Dana</Name><Telephone>0501234567</Telephone></DirectoryEntry>"

    assert xml =~
             "<DirectoryEntry><Name>Front &amp; desk</Name><Telephone>101</Telephone></DirectoryEntry>"
  end

  test "time: west of UTC, half hours, a fourth Friday, no summer time" do
    assert {"Time_Zone", "GMT-05:00"} in Cisco.time(PosixTz.rule("America/New_York"))

    assert Cisco.time(PosixTz.rule("Asia/Kolkata")) |> Enum.take(1) == [
             {"Time_Zone", "GMT+05:30"}
           ]

    assert {"Daylight_Saving_Time_Enable", "No"} in Cisco.time(PosixTz.rule("Asia/Kolkata"))

    assert {"Daylight_Saving_Time_Rule", "start=3/22/5/2;end=10/-1/7/2;save=1"} in Cisco.time(
             "IST-2IDT,M3.4.5/02:00:00,M10.5.0/02:00:00"
           )
  end
end
