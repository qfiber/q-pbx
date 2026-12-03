defmodule QPBX.Integrations.SyslogTest do
  @moduledoc "Call and fax records to syslog: the line, UDP from a real event, TCP framing and a refused connection, the settings."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Events.{CallRecorded, FaxSent}
  alias QPBX.Integrations.Syslog

  @actor {:system, "test"}

  defp call(t) do
    %CallRecorded{
      tenant_id: t.id,
      call_id: Ecto.UUID.generate(),
      direction: "inbound",
      caller_number: "0501234567",
      destination: "+97221234567",
      started_at: ~U[2026-12-03 10:00:00Z],
      answered_at: ~U[2026-12-03 10:00:05Z],
      ended_at: ~U[2026-12-03 10:01:05Z],
      duration: 65,
      billsec: 60,
      disposition: "answered",
      hangup_cause: "NORMAL_CLEARING"
    }
  end

  defp json(line) do
    [_, json] = String.split(line, " - ", parts: 3) |> Enum.drop(1)
    Jason.decode!(json)
  end

  test "an RFC 5424 line: priority, version, app, message id, the record as JSON" do
    t = tenant_fixture()
    {msgid, data} = Syslog.record(call(t))
    line = Syslog.line(msgid, data)
    assert line =~ ~r/^<134>1 \d{4}-\d\d-\d\dT[\d:.]+Z \S+ qpbx - call - \{/
    j = json(line)
    assert j["type"] == "call" and j["tenant"]["slug"] == t.slug
    assert j["from"] == "0501234567" and j["talk_seconds"] == 60 and j["result"] == "answered"

    {"fax", f} =
      Syslog.record(%FaxSent{
        tenant_id: t.id,
        fax_id: "f1",
        status: "sent",
        to: "+97231234567",
        pages: 3,
        at: ~U[2026-12-03 10:00:00Z]
      })

    assert f.direction == "out" and f.pages == 3
    assert Syslog.record(:other) == nil
  end

  test "a stored call reaches a UDP server; nothing is sent while off" do
    t = tenant_fixture()
    {:ok, sock} = :gen_udp.open(0, [:binary, active: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(sock)
    start_supervised!(Syslog)

    QPBX.Events.publish(call(t))
    refute_receive {:udp, ^sock, _, _, _}, 200

    {:ok, _} =
      Core.update_platform_settings(
        %{syslog_enabled: true, syslog_host: "127.0.0.1", syslog_port: port},
        @actor
      )

    QPBX.Events.publish(call(t))
    assert_receive {:udp, ^sock, _, _, line}, 2_000
    assert json(line)["to"] == "+97221234567"
  end

  test "TCP: the test line framed by its length; a server that is not there is an error" do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listen)

    s = %{
      Core.platform_settings()
      | syslog_transport: "tcp",
        syslog_host: "127.0.0.1",
        syslog_port: port
    }

    task = Task.async(fn -> Syslog.test(s) end)
    {:ok, conn} = :gen_tcp.accept(listen, 2_000)
    assert :ok = Task.await(task)
    {:ok, data} = :gen_tcp.recv(conn, 0, 2_000)
    [len, line] = String.split(data, " ", parts: 2)
    assert String.to_integer(len) == byte_size(line)
    assert line =~ "qpbx - test - "

    :gen_tcp.close(listen)
    assert {:error, "the server refused the connection"} = Syslog.test(s)
    assert {:error, "no syslog server set"} = Syslog.test(%{s | syslog_host: nil})
  end

  test "settings: a host is needed to switch it on; transports and ports checked" do
    assert {:error, cs} =
             Core.update_platform_settings(%{syslog_enabled: true, syslog_host: ""}, @actor)

    assert %{syslog_host: [_]} = errors_on(cs)

    assert {:error, _} =
             Core.update_platform_settings(%{syslog_transport: "carrier-pigeon"}, @actor)

    assert {:error, _} = Core.update_platform_settings(%{syslog_port: 70_000}, @actor)
    {:ok, s} = Core.update_platform_settings(%{syslog_transport: "tls"}, @actor)
    assert Core.PlatformSettings.syslog_port(s) == 6514
  end
end
