defmodule QPBX.Integrations.SyslogTest do
  @moduledoc "Call and fax records to syslog: the line, UDP from a real event, TCP framing and a refused connection, lines kept and retried while the server is away, the settings."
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

  test "a server that is away: lines wait in order and go once it answers" do
    t = tenant_fixture()
    # A free port with nothing listening on it yet.
    {:ok, probe} = :gen_tcp.listen(0, reuseaddr: true)
    {:ok, port} = :inet.port(probe)
    :gen_tcp.close(probe)

    {:ok, _} =
      Core.update_platform_settings(
        %{
          syslog_enabled: true,
          syslog_host: "127.0.0.1",
          syslog_port: port,
          syslog_transport: "tcp"
        },
        @actor
      )

    pid = start_supervised!(Syslog)
    first = %{call(t) | caller_number: "0501111111"}
    QPBX.Events.publish(first)
    QPBX.Events.publish(%{call(t) | caller_number: "0502222222"})
    # Both kept, a retry set (state read after the two events are handled).
    assert %{size: 2, retry: ref} = :sys.get_state(pid)
    assert is_reference(ref)

    {:ok, listen} = :gen_tcp.listen(port, [:binary, active: false, reuseaddr: true])
    send(pid, :retry)
    {:ok, conn} = :gen_tcp.accept(listen, 2_000)
    lines = recv_lines(conn, 2)
    assert Enum.map(lines, &json(&1)["from"]) == ["0501111111", "0502222222"]
    assert %{size: 0, retry: nil} = :sys.get_state(pid)
  end

  defp audit_to(port) do
    {:ok, s} =
      Core.update_platform_settings(
        %{
          syslog_audit: true,
          syslog_host: "127.0.0.1",
          syslog_port: port,
          syslog_transport: "tcp"
        },
        @actor
      )

    s
  end

  test "the audit log: every entry in order, kept while the server is away, also turning it off" do
    # Starts from now: nothing older is sent.
    {:ok, _} = Core.audit(@actor, "test.old", nil, %{})
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listen)
    pid = start_supervised!(Syslog)
    audit_to(port)
    send(pid, :audit)
    :sys.get_state(pid)
    # In a test everything is one transaction, which the starting place includes.
    t = tenant_fixture()
    {:ok, _} = Core.audit(@actor, "test.new", t, %{password: "s3cret", limit: 5})
    send(pid, :audit)
    {:ok, conn} = :gen_tcp.accept(listen, 2_000)
    :sys.get_state(pid)
    assert %{waiting: 0, sent_at: %DateTime{}} = Core.log_export_state()

    {:ok, data} = :gen_tcp.recv(conn, 0, 2_000)
    assert data =~ ~r/<133>1 \S+ \S+ qpbx - audit - \{/
    assert data =~ "test.new" and data =~ t.name and not (data =~ "s3cret")

    # The server goes away: the next entries wait, and none is lost to the closed connection.
    :gen_tcp.close(conn)
    :gen_tcp.close(listen)
    {:ok, _} = Core.audit(@actor, "test.away", t, %{})
    send(pid, :audit)
    :sys.get_state(pid)
    assert %{waiting: 1} = Core.log_export_state()
    {:ok, listen} = :gen_tcp.listen(port, [:binary, active: false, reuseaddr: true])
    send(pid, :audit)
    {:ok, conn} = :gen_tcp.accept(listen, 2_000)
    assert [line] = recv_lines(conn, 1)
    assert json(line)["action"] == "test.away" and json(line)["target"]["name"] == t.name

    # Whoever turns it off is told on: that entry still goes.
    {:ok, _} = Core.update_platform_settings(%{syslog_audit: false}, @actor)
    send(pid, :audit)
    assert [line] = recv_lines(conn, 1)

    assert %{"action" => "platform_settings.update", "changes" => %{"syslog_audit" => false}} =
             json(line)

    # Off, entries wait; on again, they are sent.
    {:ok, _} = Core.audit(@actor, "test.off", nil, %{})
    send(pid, :audit)
    :sys.get_state(pid)
    assert %{waiting: 1} = Core.log_export_state()
    audit_to(port)
    send(pid, :audit)

    assert Enum.map(recv_lines(conn, 2), &json(&1)["action"]) ==
             ["test.off", "platform_settings.update"]
  end

  test "an audit entry too long for a log server says so instead of being cut in the middle" do
    entry = %Core.AuditLog{
      id: Ecto.UUID.generate(),
      action: "x",
      inserted_at: DateTime.utc_now(),
      changes: %{text: String.duplicate("a", 9_000)}
    }

    assert %{"action" => "x", "changes" => %{"cut" => _}} = json(Syslog.audit_line(entry))
  end

  # Octet-counted lines from a TCP stream, as many as asked for.
  defp recv_lines(conn, n, buf \\ "", acc \\ [])
  defp recv_lines(_conn, 0, _buf, acc), do: Enum.reverse(acc)

  defp recv_lines(conn, n, buf, acc) do
    with [len, rest] <- String.split(buf, " ", parts: 2),
         len = String.to_integer(len),
         <<line::binary-size(len), more::binary>> <- rest do
      recv_lines(conn, n - 1, more, [line | acc])
    else
      _ ->
        {:ok, data} = :gen_tcp.recv(conn, 0, 2_000)
        recv_lines(conn, n, buf <> data, acc)
    end
  end

  test "settings: a host is needed to switch it on; transports and ports checked" do
    assert {:error, cs} =
             Core.update_platform_settings(%{syslog_enabled: true, syslog_host: ""}, @actor)

    assert %{syslog_host: [_]} = errors_on(cs)

    assert {:error, _} =
             Core.update_platform_settings(%{syslog_transport: "carrier-pigeon"}, @actor)

    assert {:error, _} = Core.update_platform_settings(%{syslog_port: 70_000}, @actor)

    assert {:error, _} =
             Core.update_platform_settings(%{syslog_audit: true, syslog_host: ""}, @actor)

    assert {:error, cs} = Core.update_platform_settings(%{syslog_ca_pem: "text"}, @actor)
    assert %{syslog_ca_pem: [_]} = errors_on(cs)
    {:ok, s} = Core.update_platform_settings(%{syslog_transport: "tls"}, @actor)
    assert Core.PlatformSettings.syslog_port(s) == 6514
  end
end
