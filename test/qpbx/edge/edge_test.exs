defmodule QPBX.EdgeTest do
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Edge.Registrations
  alias QPBX.Telephony.DeviceFamilies

  @actor {:system, "test"}

  setup do
    old = Application.get_env(:qpbx, QPBX.Edge)

    Application.put_env(:qpbx, QPBX.Edge,
      jsonrpc_url: "http://kamailio.test/RPC",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    on_exit(fn -> Application.put_env(:qpbx, QPBX.Edge, old || []) end)
    %{platform: Core.scope_for(platform_admin_fixture())}
  end

  # A fake Kamailio: answers uac.reg_dump with `dump`, records every call.
  defp kamailio(dump) do
    test = self()

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"method" => method, "params" => params} = Jason.decode!(body)
      send(test, {:rpc, method, params})

      Req.Test.json(conn, %{
        "jsonrpc" => "2.0",
        "result" => if(method == "uac.reg_dump", do: dump, else: "ok"),
        "id" => 1
      })
    end)
  end

  test "reload asks Kamailio to reload one htable; trunks also reload the dispatcher" do
    kamailio([])
    assert :ok = QPBX.Edge.reload("credentials")
    assert_received {:rpc, "htable.reload", ["credentials"]}
    assert :ok = QPBX.Edge.reload_trunks()
    assert_received {:rpc, "htable.reload", ["trunks"]}
    assert_received {:rpc, "dispatcher.reload", []}
  end

  test "registered devices come from Kamailio's location table (brief and full dumps)" do
    Req.Test.stub(__MODULE__, fn conn ->
      Req.Test.json(conn, %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "result" => %{
          "Domains" => [
            %{
              "Domain" => %{
                "Domain" => "location",
                "AoRs" => [
                  %{"AoR" => "101-desk@acme.pbx.test"},
                  %{"Info" => %{"AoR" => "102-meow@other.pbx.test"}}
                ]
              }
            }
          ]
        }
      })
    end)

    assert QPBX.Edge.registered_devices() ==
             [{"101-desk", "acme.pbx.test"}, {"102-meow", "other.pbx.test"}]

    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 500, ""))
    assert QPBX.Edge.registered_devices() == []
  end

  test "call control hears from Kamailio which logins are on IPv6 (after a restart)" do
    contact = fn socket -> %{"Contact" => %{"Socket" => socket}} end

    Req.Test.stub(__MODULE__, fn conn ->
      Req.Test.json(conn, %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "result" => %{
          "Domains" => [
            %{
              "Domain" => %{
                "AoRs" => [
                  %{
                    "Info" => %{
                      "AoR" => "101@acme.pbx.test",
                      "Contacts" => [contact.("udp:[2001:db8::5]:5060")]
                    }
                  },
                  %{
                    "Info" => %{
                      "AoR" => "102@acme.pbx.test",
                      "Contacts" => [contact.("tls:192.0.2.5:5061")]
                    }
                  }
                ]
              }
            }
          ]
        }
      })
    end)

    QPBX.Telephony.device_contact("102", "acme.pbx.test", "2001:db8::9:5060", "udp")
    assert :ok = QPBX.Edge.sync_device_families()
    assert DeviceFamilies.profile("101", "acme.pbx.test") == "qpbx6"
    refute DeviceFamilies.tls?("101", "acme.pbx.test")
    assert DeviceFamilies.profile("102", "acme.pbx.test") == "qpbx"
    assert DeviceFamilies.tls?("102", "acme.pbx.test")
    QPBX.Telephony.device_contact("101", "acme.pbx.test", nil, nil)
    QPBX.Telephony.device_contact("102", "acme.pbx.test", nil, nil)
  end

  test "an error answer is reported" do
    Req.Test.stub(
      __MODULE__,
      &Req.Test.json(&1, %{"jsonrpc" => "2.0", "error" => %{"code" => 500}, "id" => 1})
    )

    assert {:error, _} = QPBX.Edge.reload("domains")
  end

  test "registration trunks are pushed with their password; up-to-date ones are left alone; stale ones removed",
       %{platform: p} do
    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{
          name: "R",
          auth_mode: "registration",
          username: "acct",
          password: "s3cret",
          addresses: [%{host: "sip.carrier.example", port: 5070, transport: "tcp"}]
        },
        @actor
      )

    {:ok, _ip} =
      Core.create_trunk(
        p,
        %{name: "I", auth_mode: "ip", addresses: [%{host: "192.0.2.9"}]},
        @actor
      )

    kamailio([%{"l_uuid" => "stale-trunk"}])
    assert :ok = Registrations.sync()

    assert_received {:rpc, "uac.reg_add",
                     [
                       id,
                       id,
                       _domain,
                       "acct",
                       "sip.carrier.example",
                       ".",
                       "acct",
                       "s3cret",
                       ".",
                       proxy,
                       300,
                       0,
                       0,
                       ".",
                       "."
                     ]}

    assert id == trunk.id
    assert proxy == "sip:sip.carrier.example:5070;transport=tcp"
    assert_received {:rpc, "uac.reg_remove", ["stale-trunk"]}
    refute_received {:rpc, "uac.reg_add", _}

    # Kamailio already has exactly this record: nothing to do.
    current = Registrations.record(Core.registration_trunks() |> hd())
    kamailio([current])
    assert :ok = Registrations.sync()
    refute_received {:rpc, "uac.reg_add", _}
    refute_received {:rpc, "uac.reg_remove", _}

    assert %{"r_domain" => "sip.carrier.example", "auth_username" => user, "r_username" => user} =
             current

    # A login and a domain of their own (#116), pushed as they change.
    {:ok, _} =
      Core.update_trunk(
        p,
        Core.get_trunk!(p, trunk.id),
        %{auth_username: "+1555@ims.example", domain: " ims.example "},
        @actor
      )

    assert %{
             "r_username" => ^user,
             "auth_username" => "+1555@ims.example",
             "r_domain" => "ims.example",
             "auth_proxy" => ^proxy
           } = Registrations.record(Core.registration_trunks() |> hd())

    assert :ok = Registrations.sync()
    assert_received {:rpc, "uac.reg_add", _}

    for bad <- [%{auth_username: ~s(a"b)}, %{auth_username: "a b"}, %{domain: "no domain"}],
        do: assert({:error, _} = Core.update_trunk(p, Core.get_trunk!(p, trunk.id), bad, @actor))

    # A changed password is pushed again.
    kamailio([%{current | "auth_password" => "old"}])
    assert :ok = Registrations.sync()
    assert_received {:rpc, "uac.reg_add", _}
  end

  test "a registration trunk at an IPv6 registrar registers from the service IPv6", %{
    platform: p
  } do
    Application.put_env(
      :qpbx,
      QPBX.Edge,
      Keyword.put(Application.get_env(:qpbx, QPBX.Edge), :service_ips, [
        "192.0.2.1",
        "2001:db8::1"
      ])
    )

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{
          name: "V6",
          auth_mode: "registration",
          username: "acct",
          password: "s3cret",
          addresses: [%{host: "2001:db8::50", port: 5060, transport: "udp"}]
        },
        @actor
      )

    rec = Registrations.record(Core.registration_trunks() |> Enum.find(&(&1.id == trunk.id)))
    assert rec["auth_proxy"] == "sip:[2001:db8::50]:5060"
    assert rec["socket"] == "udp:[2001:db8::1]:5060"
    assert rec["contact_addr"] == "[2001:db8::1]:5060"

    # Registered with over TLS: the carrier calls back over TLS.
    tls = &%{trunk | addresses: [%{host: &1, port: 5061, transport: "tls", priority: 1}]}

    assert Registrations.record(tls.("2001:db8::50"))["contact_addr"] ==
             "[2001:db8::1]:5061;transport=tls"

    rec = Registrations.record(tls.("sip.carrier.example"))
    assert rec["contact_addr"] == "192.0.2.1:5061;transport=tls"
    refute rec["socket"]

    # A cell whose app runs on another server than its edge: the edge's address.
    env = Application.get_env(:qpbx, QPBX.Edge)
    Application.put_env(:qpbx, QPBX.Edge, Keyword.put(env, :edge_ipv4, "192.0.2.7"))
    rec = Registrations.record(tls.("sip.carrier.example"))
    assert rec["contact_addr"] == "192.0.2.7:5061;transport=tls"
  end

  test "behind NAT, a trunk registers with its own address for us", %{platform: p} do
    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{
          name: "Line",
          auth_mode: "registration",
          username: "acct",
          password: "s3cret",
          own_address: "10.20.30.40",
          addresses: [%{host: "10.99.0.1"}]
        },
        @actor
      )

    env = Application.get_env(:qpbx, QPBX.Edge)
    ips = &Application.put_env(:qpbx, QPBX.Edge, Keyword.put(env, :service_ips, &1))
    contact = &Registrations.record(&1)["contact_addr"]
    tls = %{trunk | addresses: [%{host: "10.99.0.1", port: 5061, transport: "tls", priority: 1}]}

    ips.(["203.0.113.5", "192.168.50.10"])
    assert contact.(trunk) == "10.20.30.40:5060"
    assert contact.(tls) == "10.20.30.40:5061;transport=tls"
    assert contact.(%{trunk | own_address: nil}) == nil

    # Not behind NAT, Kamailio does not rewrite calls either.
    ips.(["192.168.50.10"])
    assert contact.(trunk) == nil
  end

  test "a registration trunk's addresses are its carrier's sources in Kamailio's address view",
       %{platform: p} do
    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{
          name: "R",
          auth_mode: "registration",
          username: "acct",
          password: "s3cret",
          addresses: [%{host: "192.0.2.77"}, %{host: "unresolvable.invalid", priority: 2}]
        },
        @actor
      )

    {:ok, v6} =
      Core.create_trunk(
        p,
        %{
          name: "R6",
          auth_mode: "registration",
          username: "acct",
          password: "s3cret",
          addresses: [%{host: "2001:db8::50"}]
        },
        @actor
      )

    {:ok, _ip} =
      Core.create_trunk(
        p,
        %{name: "I", auth_mode: "ip", addresses: [%{host: "192.0.2.9"}]},
        @actor
      )

    kamailio([])
    assert :ok = Registrations.sync()
    assert_received {:rpc, "permissions.addressReload", []}

    %{rows: rows} =
      QPBX.Repo.query!(
        "SELECT grp, ip_addr, mask FROM kamailio.address WHERE grp > 2 ORDER BY ip_addr"
      )

    assert rows == [
             [1000 + trunk.edge_id, "192.0.2.77", 32],
             [1000 + v6.edge_id, "2001:db8::50", 128]
           ]

    # Nothing changed: no reload. A disabled trunk leaves the view.
    assert :ok = Registrations.sync()
    refute_received {:rpc, "permissions.addressReload", []}
    {:ok, _} = Core.update_trunk(p, trunk, %{enabled: false}, @actor)

    assert %{rows: [["2001:db8::50"]]} =
             QPBX.Repo.query!("SELECT ip_addr FROM kamailio.address WHERE grp > 2")
  end

  test "without a configured Kamailio nothing is sent" do
    Application.put_env(:qpbx, QPBX.Edge, [])
    assert :ok = QPBX.Edge.reload("domains")
    assert :ok = Registrations.sync()
  end
end
