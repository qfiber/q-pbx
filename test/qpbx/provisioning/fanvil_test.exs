defmodule QPBX.Provisioning.FanvilTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.{Core, Provisioning, Repo}
  alias QPBX.Provisioning.Fanvil

  @actor {:system, "test"}
  @ua "Fanvil X4U 2.12.20 0c383e123456"
  @mac "0c383e123456"

  setup do
    t = tenant_fixture()
    Repo.update!(Ecto.Changeset.change(t, timezone: "Asia/Jerusalem", locale: "en"))
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Front desk"}, @actor)

    {:ok, dev, pw} =
      Core.add_device(
        scope,
        ext,
        %{label: "", kind: "desk_phone", mac: "0C:38:3E:12:34:56", model: "Fanvil X4U"},
        @actor
      )

    %{t: t, scope: scope, dev: dev, pw: pw}
  end

  defp fetch do
    {:ok, :fanvil, @mac} = Provisioning.file("#{@mac}.cfg", @ua)

    {:ok, cfg} =
      Provisioning.fetch(%{
        format: :fanvil,
        mac: @mac,
        password: nil,
        ip: nil,
        user_agent: @ua,
        base_url: "https://portal.example.test"
      })

    {cfg,
     for(
       line <- String.split(cfg, "\n"),
       [k, v] <- [String.split(line, ":", parts: 2)],
       not String.starts_with?(k, ["<", "--"]),
       into: %{},
       do: {String.trim_trailing(k), v}
     )}
  end

  test "<mac>.cfg: Fanvil's when a Fanvil asks; Yealink's and Alcatel's stay theirs" do
    assert {:ok, :fanvil, @mac} = Provisioning.file("#{@mac}.cfg", @ua)
    assert {:ok, :yealink, _} = Provisioning.file("#{@mac}.cfg", "Yealink SIP-T46U 108.86.0.20")
    assert {:ok, :alcatel, _} = Provisioning.file("#{@mac}.cfg", nil)
  end

  test "the account over TLS 1.2 with SRTP, fetching here once a day, the time zone",
       %{t: t, dev: dev, pw: pw} do
    {cfg, s} = fetch()
    assert String.starts_with?(cfg, "<<VOIP CONFIG FILE>>Version:2.0002")
    assert String.ends_with?(cfg, "<<END OF FILE>>\n")

    assert %{
             "SIP Pswd Encryption" => "0",
             "Language" => "0",
             "SIP1 Phone Number" => "101",
             "SIP1 Display Name" => "Front desk",
             "SIP1 Register Port" => "5061",
             "SIP1 Register TTL" => "120",
             "SIP1 Transport" => "3",
             "SIP1 TLS Version" => "2",
             "SIP1 Media Crypto" => "2",
             "SIP1 NAT UDPUpdate" => "2",
             "SIP1 UDPUpdate TTL" => "20",
             "SIP1 MWI Num" => "*97",
             "Download Username" => "phone",
             "Download Server IP" => "https://portal.example.test/prov",
             "Download Protocol" => "5",
             "Download Interval" => "24",
             "Download CommonConf" => "0",
             "Time Zone" => "8",
             "Enable DST" => "1",
             "DST End Wday" => "0"
           } = s

    assert s["SIP1 Register Addr"] == t.sip_domain and s["SIP1 Proxy Addr"] == t.sip_domain
    assert s["SIP1 Register Pswd"] == pw and s["SIP1 Proxy Pswd"] == pw
    assert s["Download Password"] == Repo.reload!(dev).prov_secret
    # Names past 19 characters are cut there, as the format spells them.
    assert cfg =~ "\nDownload CommonConf:0\n"
    refute cfg =~ "Fkey"
  end

  test "keys: as many as each model family has, at most sixteen", %{scope: scope, dev: dev} do
    {:ok, _} =
      Core.save_device_keys(
        scope,
        dev.id,
        [%{position: 2, extension: "101", label: "Me"}, %{position: 16, extension: "101"}],
        @actor
      )

    {_, s} = fetch()
    assert %{"Fkey1 Type" => "2", "Fkey1 Value" => "SIP1"} = s
    assert %{"Fkey2 Type" => "1", "Fkey2 Value" => "101@1/bc101", "Fkey2 Title" => "Me"} = s
    assert s["Fkey16 Type"] == "1" and not Map.has_key?(s, "Fkey17 Type")

    Repo.update!(Ecto.Changeset.change(Repo.reload!(dev), model: "X3U"))
    {_, s} = fetch()
    assert s["Fkey3 Type"] == "0" and not Map.has_key?(s, "Fkey4 Type")

    Repo.update!(Ecto.Changeset.change(Repo.reload!(dev), model: "Fanvil X301"))
    {cfg, _} = fetch()
    refute cfg =~ "Fkey" or cfg =~ "PHONE CONFIG MODULE"

    for {model, n} <- [
          {"X1S", 2},
          {"X1SP", 2},
          {"X3SG", 2},
          {"X3U Pro", 3},
          {"X303", 3},
          {"X301", 0},
          {"V61", 12},
          {"V62", 16},
          {"V64", 16},
          {"V65", 16},
          {"X4U", 16},
          {"X5U", 16},
          {"X6U", 16},
          {"X7C", 16},
          {"X210", 16},
          {nil, 16}
        ],
        do: assert(Fanvil.key_count(model) == n, model || "no model")
  end
end
