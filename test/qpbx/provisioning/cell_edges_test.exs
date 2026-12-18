defmodule QPBX.Provisioning.CellEdgesTest do
  # Not async: sets the application's provisioning config.
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Provisioning}

  setup do
    t = tenant_fixture()
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Desk"}, {:system, "test"})

    {:ok, _, _} =
      Core.add_device(
        scope,
        ext,
        %{label: "", kind: "desk_phone", mac: "00:0B:82:65:43:21"},
        {:system, "test"}
      )

    old = Application.get_env(:qpbx, Provisioning)
    on_exit(fn -> Application.put_env(:qpbx, Provisioning, old || []) end)
    %{tenant: t}
  end

  defp fetch do
    {:ok, xml} =
      Provisioning.fetch(%{
        mac: "000b82654321",
        password: nil,
        ip: "198.51.100.7",
        user_agent: "Grandstream GRP2612G 1.0.9.78",
        base_url: "https://portal.example.test"
      })

    xml
  end

  test "a cell's two edges: the outbound proxy and its backup; the SIP server stays the domain",
       %{tenant: t} do
    Application.put_env(:qpbx, Provisioning, edges: ["sip-a.example.test", "sip-b.example.test"])
    xml = fetch()
    assert xml =~ "<P47>#{t.sip_domain}:5061</P47>"
    assert xml =~ "<P48>sip-a.example.test:5061</P48>"
    assert xml =~ "<P20047>sip-b.example.test:5061</P20047>"
  end

  test "an adapter: each port with a device gets both edges", %{tenant: t} do
    Application.put_env(:qpbx, Provisioning, edges: ["sip-a.example.test", "sip-b.example.test"])
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(scope, %{number: "201", name: "Fax"}, {:system, "test"})
    attrs = %{label: "ata", kind: "ata", mac: "00:0B:82:AA:BB:CC", port: 2}
    {:ok, _, _} = Core.add_device(scope, ext, attrs, {:system, "test"})

    {:ok, xml} =
      Provisioning.fetch(%{
        mac: "000b82aabbcc",
        password: nil,
        ip: "198.51.100.7",
        user_agent: "Grandstream HT802 1.0.43.11",
        base_url: "https://portal.example.test"
      })

    assert xml =~ "<P748>sip-a.example.test:5061</P748>"
    assert xml =~ "<P2433>sip-b.example.test:5061</P2433>"
    # Port 1 has no device: switched off, no proxy.
    refute xml =~ "<P48>" or xml =~ "<P2333>"
  end

  test "Yealink, Fanvil, Poly, Cisco and Snom: the first edge, then the second", %{tenant: t} do
    Application.put_env(:qpbx, Provisioning, edges: ["sip-a.example.test", "sip-b.example.test"])
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(scope, %{number: "301", name: "Hall"}, {:system, "test"})

    get = fn label, mac, format, file ->
      attrs = %{label: label, kind: "desk_phone", mac: mac}
      {:ok, _, _} = Core.add_device(scope, ext, attrs, {:system, "test"})
      req = %{format: format, file: file, mac: mac, password: nil, ip: nil, user_agent: nil}
      {:ok, body} = Provisioning.fetch(Map.put(req, :base_url, "https://portal.example.test"))
      body
    end

    yealink = get.("y", "805ec0654321", :yealink, "805ec0654321.cfg")
    assert yealink =~ "account.1.outbound_proxy.1.address = sip-a.example.test\n"
    assert yealink =~ "account.1.outbound_proxy.2.address = sip-b.example.test\n"
    assert yealink =~ "account.1.sip_server.1.address = #{t.sip_domain}\n"

    fanvil = get.("f", "0c383e654321", :fanvil, "0c383e654321.cfg")
    assert fanvil =~ "SIP1 Proxy Addr    :sip-a.example.test\n"
    assert fanvil =~ "SIP1 BakProxy Addr :sip-b.example.test\n"

    poly = get.("p", "0004f2654321", :poly, "0004f2654321-qpbx.cfg")
    assert poly =~ ~s(reg.1.address="301-p@#{t.sip_domain}")
    assert poly =~ ~s(reg.1.server.1.address="sip-a.example.test")
    assert poly =~ ~s(reg.1.server.2.address="sip-b.example.test")

    cisco = get.("c", "00562b654321", :cisco, "00562b654321.xml")
    assert cisco =~ ~s(<Outbound_Proxy_1_ ua="na">sip-a.example.test:5061<)
    assert cisco =~ ~s(<Alternate_Outbound_Proxy_1_ ua="na">sip-b.example.test:5061<)
    assert cisco =~ ~s(<Proxy_1_ ua="na">#{t.sip_domain}:5061<)

    snom = get.("s", "000413abcdef", :snom, "000413ABCDEF.xml")

    assert snom =~
             ~s(<user_outbound idx="1" perm="R">sip-a.example.test:5061;transport=tls,sip-b.example.test:5061;transport=tls<)
  end

  test "a single server: no outbound proxy" do
    Application.put_env(:qpbx, Provisioning, edges: [])
    refute fetch() =~ "<P48>"
  end
end
