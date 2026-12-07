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

  test "a single server: no outbound proxy" do
    Application.put_env(:qpbx, Provisioning, edges: [])
    refute fetch() =~ "<P48>"
  end
end
