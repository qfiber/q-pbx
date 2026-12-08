defmodule QPBX.Edge.BansTest do
  use QPBX.DataCase, async: false
  alias QPBX.Edge.Bans
  alias QPBX.Events.EdgeAlert

  setup do
    QPBX.FakeHelper.reset()
    old = Application.get_env(:qpbx, QPBX.Edge)

    Application.put_env(:qpbx, QPBX.Edge,
      jsonrpc_url: "http://kamailio.test/RPC",
      req_options: [plug: {Req.Test, __MODULE__}],
      ban_seconds: 3600
    )

    on_exit(fn -> Application.put_env(:qpbx, QPBX.Edge, old || []) end)
  end

  # A fake Kamailio holding the given htable contents.
  defp kamailio(tables) do
    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"params" => [name]} = Jason.decode!(body)

      items =
        for {k, v} <- Map.get(tables, name, []), do: %{"name" => k, "value" => v, "type" => "str"}

      Req.Test.json(conn, %{
        "jsonrpc" => "2.0",
        "result" => [%{"entry" => 1, "size" => length(items), "slot" => items}],
        "id" => 1
      })
    end)
  end

  defp blocks,
    do: QPBX.Firewall.list_entries(level: "platform") |> Enum.filter(&(&1.kind == "block"))

  test "every ban is stored; whole-address bans also go to the firewall; each once, even after an app restart" do
    kamailio(%{"ipban" => [{"203.0.113.40", "scanner"}, {"203.0.113.41|5062", "auth failures"}]})
    state = Bans.poll(%{alerted: MapSet.new()})
    assert [%{cidr: "203.0.113.40", reason: "auto: scanner"}] = blocks()

    assert [
             %{key: "203.0.113.40", port: nil},
             %{key: "203.0.113.41|5062", ip: "203.0.113.41", port: 5062}
           ] =
             Enum.sort_by(QPBX.Edge.list_bans(), & &1.key)

    for b <- QPBX.Edge.list_bans(),
        do: assert_in_delta(DateTime.diff(b.expires_at, DateTime.utc_now()), 3600, 5)

    # The next round, and a restarted app (empty state), write nothing new.
    QPBX.Repo.delete_all(QPBX.Firewall.Entry)
    _ = Bans.poll(state)
    _ = Bans.poll(%{alerted: MapSet.new()})
    assert blocks() == []

    # What Kamailio loads at start: the stored bans with their expiry.
    %{rows: rows} =
      QPBX.Repo.query!(
        "SELECT key_name, key_value, expires FROM kamailio.ipban ORDER BY key_name"
      )

    assert [["203.0.113.40", "scanner", e1], ["203.0.113.41|5062", "auth failures", _]] = rows
    assert_in_delta e1, System.os_time(:second) + 3600, 5
    _ = QPBX.Firewall.sync_status()
  end

  test "the ban length comes from the settings" do
    {:ok, _} = QPBX.Edge.update_settings(%{ban_seconds: 120}, {:system, "test"})
    kamailio(%{"ipban" => [{"203.0.113.42", "flood"}]})
    _ = Bans.poll(%{alerted: MapSet.new()})
    [ban] = QPBX.Edge.list_bans()
    assert_in_delta DateTime.diff(ban.expires_at, DateTime.utc_now()), 120, 5
    assert [%{expires_at: until}] = blocks()
    assert_in_delta DateTime.diff(until, DateTime.utc_now()), 120, 5
    _ = QPBX.Firewall.sync_status()
  end

  test "lifting a ban removes it in Kamailio, on disk and in the firewall" do
    test = self()

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"method" => method, "params" => params} = Jason.decode!(body)
      send(test, {:rpc, method, params})

      items =
        if params == ["ipban"], do: [%{"name" => "203.0.113.43", "value" => "flood"}], else: []

      Req.Test.json(conn, %{"jsonrpc" => "2.0", "result" => [%{"slot" => items}], "id" => 1})
    end)

    _ = Bans.poll(%{alerted: MapSet.new()})
    assert [_] = blocks()
    :ok = QPBX.Edge.lift_ban("203.0.113.43", {:system, "test"})
    assert_received {:rpc, "htable.delete", ["ipban", "203.0.113.43"]}
    assert QPBX.Edge.list_bans() == []
    assert blocks() == []
    _ = QPBX.Firewall.sync_status()
  end

  test "bans of allowed addresses are lifted in Kamailio and never reach the firewall" do
    actor = {:system, "test"}
    tenant = QPBX.Fixtures.tenant_fixture()
    other = QPBX.Fixtures.tenant_fixture()

    {:ok, _} =
      QPBX.Firewall.create_entry(
        %{
          level: "platform",
          kind: "allow",
          scope: "sip",
          cidr: "198.51.100.0/24",
          reason: "carrier"
        },
        actor
      )

    {:ok, _} =
      QPBX.Firewall.create_entry(
        %{
          level: "tenant",
          tenant_id: tenant.id,
          kind: "allow",
          scope: "sip",
          cidr: "192.0.2.0/28",
          reason: "HQ"
        },
        actor
      )

    test = self()

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"method" => method, "params" => params} = Jason.decode!(body)
      send(test, {:rpc, method, params})

      own = "auth failures " <> tenant.sip_domain

      items =
        if params == ["ipban"],
          do:
            for(
              {k, v} <- [
                {"198.51.100.7", "flood"},
                # A deleted device failing from an allowlisted address: banned by its port.
                {"198.51.100.8|5070", "auth failures " <> tenant.sip_domain <> " 205-desk"},
                {"192.0.2.3", own},
                {"192.0.2.3|5060", own},
                {"192.0.2.4", "auth failures " <> other.sip_domain},
                {"203.0.113.60", "flood"}
              ],
              do: %{"name" => k, "value" => v}
            ),
          else: []

      Req.Test.json(conn, %{"jsonrpc" => "2.0", "result" => [%{"slot" => items}], "id" => 1})
    end)

    _ = Bans.poll(%{alerted: MapSet.new()})
    assert_received {:rpc, "htable.delete", ["ipban", "198.51.100.7"]}
    refute_received {:rpc, "htable.delete", ["ipban", "198.51.100.8|5070"]}
    assert_received {:rpc, "htable.delete", ["ipban", "192.0.2.3"]}
    refute_received {:rpc, "htable.delete", ["ipban", "192.0.2.3|5060"]}
    # An office IP banned for another tenant's logins stays banned, in the firewall too.
    refute_received {:rpc, "htable.delete", ["ipban", "192.0.2.4"]}
    assert ["192.0.2.4", "203.0.113.60"] = blocks() |> Enum.map(& &1.cidr) |> Enum.sort()
    _ = QPBX.Firewall.sync_status()
  end

  test "a failed-login ban names the domain and the login, cut short and printable" do
    QPBX.Events.subscribe(QPBX.Events.EdgeBanned)

    kamailio(%{
      "ipban" => [
        {"203.0.113.50|5060", "auth failures t1.pbx.test 205-desk"},
        {"203.0.113.51|5060", "auth failures t1.pbx.test " <> String.duplicate("x", 100) <> "\n"},
        {"203.0.113.52|5060", "auth failures t1.pbx.test"}
      ]
    })

    _ = Bans.poll(%{alerted: MapSet.new()})

    for {ip, login} <- [
          {"203.0.113.50", "205-desk"},
          {"203.0.113.51", String.duplicate("x", 64)},
          {"203.0.113.52", nil}
        ] do
      assert_receive {:event,
                      %QPBX.Events.EdgeBanned{
                        ip: ^ip,
                        reason: "auth failures",
                        domain: "t1.pbx.test",
                        login: ^login
                      }}
    end
  end

  test "an office IP alert is announced once and audited" do
    QPBX.Events.subscribe(EdgeAlert)
    kamailio(%{"edgealert" => [{"192.0.2.9", "auth failures"}]})
    state = Bans.poll(%{alerted: MapSet.new()})
    assert_receive {:event, %EdgeAlert{ip: "192.0.2.9", reason: "auth failures"}}
    _ = Bans.poll(state)
    refute_receive {:event, %EdgeAlert{}}, 50
    assert Enum.any?(QPBX.Core.list_audit_logs(), &(&1.action == "edge.office_ip_alert"))
  end

  test "Kamailio unreachable: state kept, nothing written" do
    Req.Test.stub(__MODULE__, &Req.Test.transport_error(&1, :econnrefused))
    state = %{alerted: MapSet.new(["1.2.3.4"])}
    assert Bans.poll(state) == state
  end
end
