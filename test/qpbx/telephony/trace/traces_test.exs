defmodule QPBX.Telephony.TracesTest do
  @moduledoc "Capture (attribution, strangers dropped), a call's ladder per view, exports, audio, retention."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Repo, Telephony}
  alias QPBX.Telephony.{Cdrs, Traces}
  alias QPBX.Telephony.Trace.{Collector, Hep, SipMessage}

  @phone {{198, 51, 100, 7}, 5060}
  @edge {{203, 0, 113, 5}, 5060}
  @kam {{127, 0, 0, 1}, 5060}
  @fs {{127, 0, 0, 1}, 5080}

  setup do
    Application.put_env(:qpbx, QPBX.Telephony.Service, ips: ["203.0.113.5"])
    on_exit(fn -> Application.delete_env(:qpbx, QPBX.Telephony.Service) end)
    pid = start_supervised!({Collector, port: nil})
    Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), pid)
    t = tenant_fixture()
    %{t: t, scope: Core.scope_for(user_fixture(t, "tenant_admin"))}
  end

  defp sip(first, call_id, extra) do
    "#{first}\r\nVia: SIP/2.0/UDP x\r\nFrom: <sip:101@#{extra}>;tag=1\r\nTo: <sip:0521234567@#{extra}>\r\n" <>
      "Call-ID: #{call_id}\r\nCSeq: 1 INVITE\r\n" <>
      ~s(Proxy-Authorization: Digest username="101", response="secret"\r\n) <>
      "Record-Route: <sip:127.0.0.1;lr>\r\nContent-Length: 0\r\n\r\n"
  end

  defp send(src, dst, payload, ms) do
    at = DateTime.add(~U[2026-11-30 10:00:00.000000Z], ms, :millisecond)
    Collector.ingest(Hep.encode(%{src: src, dst: dst, at: at, payload: payload}))
  end

  defp stored, do: Repo.all(from m in SipMessage, order_by: m.at)

  test "a tenant's domain takes the Call-ID; strangers and keep-alives are not stored; a claim takes what waited",
       %{t: t} do
    d = t.sip_domain
    send(@phone, @edge, sip("INVITE sip:0521234567@#{d} SIP/2.0", "c1", d), 0)
    send(@edge, @phone, sip("SIP/2.0 100 Trying", "c1", d), 5)
    send(@phone, @edge, sip("INVITE sip:1@scanner.example SIP/2.0", "c2", "scanner.example"), 10)
    send(@phone, @edge, "OPTIONS sip:x SIP/2.0\r\nCall-ID: c3\r\nCSeq: 1 OPTIONS\r\n\r\n", 20)

    send(
      @edge,
      @phone,
      sip("INVITE sip:036000000@carrier.example SIP/2.0", "c4", "carrier.example"),
      30
    )

    Collector.claim("c4", t.id)
    Collector.flush()

    assert [
             %{call_id: "c1", method: "INVITE"} = m,
             %{call_id: "c1", status: 100},
             %{call_id: "c4"}
           ] = stored()

    assert m.tenant_id == t.id
    refute m.payload =~ "secret"
  end

  test "the ladder: lanes, rows, the tenant view hides FreeSWITCH and masks internal addresses",
       %{t: t, scope: scope} do
    d = t.sip_domain
    uuid = Ecto.UUID.generate()

    Cdrs.insert_batch(
      [
        Cdrs.from_json(%{
          "variables" => %{
            "uuid" => uuid,
            "call_uuid" => uuid,
            "qpbx_tenant" => t.id,
            "qpbx_caller" => "101",
            "sip_call_id" => "leg-a",
            "start_epoch" => "1795800000",
            "end_epoch" => "1795800010",
            "rtp_audio_in_media_packet_count" => "990",
            "rtp_audio_in_flaw_total" => "10",
            "rtp_audio_out_media_packet_count" => "1000",
            "read_codec" => "PCMA",
            "remote_media_ip" => "198.51.100.7",
            "remote_media_port" => "4000",
            "switch_r_sdp" => "v=0\r\nc=IN IP4 192.168.1.20\r\nm=audio 4000 RTP/AVP 8\r\n"
          }
        })
      ],
      %{t.id => t.timezone}
    )

    send(@phone, @edge, sip("INVITE sip:0521234567@#{d} SIP/2.0", "leg-a", d), 0)
    send(@kam, @fs, sip("INVITE sip:0521234567@#{d} SIP/2.0", "leg-a", d), 2)
    send(@fs, @kam, sip("SIP/2.0 200 OK", "leg-a", d), 900)
    send(@edge, @phone, sip("SIP/2.0 200 OK", "leg-a", d), 901)
    # A message mirrored twice is shown once.
    send(@edge, @phone, sip("SIP/2.0 200 OK", "leg-a", d), 901)
    Collector.flush()

    tr = Telephony.call_trace(scope, uuid)
    assert [%{kind: :outside, label: {:phone, "101"}}, %{kind: :qpbx}] = tr.lanes

    assert [
             %{from: 0, to: 1, label: "INVITE"},
             %{from: 1, to: 0, label: "200 OK", offset_ms: 901.0}
           ] = tr.rows

    assert Enum.all?(tr.rows, &(not (&1.text =~ "127.0.0.1")))

    plat = Telephony.call_trace(%Core.Scope{kind: :platform}, uuid)
    assert [_, %{kind: :qpbx}, %{kind: :freeswitch}] = plat.lanes
    assert length(plat.rows) == 4

    # Another tenant never sees it.
    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    assert nil == Telephony.call_trace(other, uuid)

    assert Telephony.call_trace_text(tr, "Acme") =~ "udp 198.51.100.7:5060 -> 203.0.113.5:5060"
    pcap = Telephony.call_trace_pcap(tr)
    assert <<0xA1B2C3D4::32, 2::16, 4::16, _::binary>> = pcap
    assert byte_size(pcap) > 24 + 2 * (16 + 28)

    [leg] = tr.legs

    assert %{
             in: %{packets: 990, lost: 10, loss_pct: 1.0},
             out: %{packets: 1000},
             codec: "PCMA",
             announced: "192.168.1.20:4000",
             actual: "198.51.100.7:4000",
             corrected: true
           } = Telephony.leg_audio(leg)
  end

  test "retention: older than the plan's days goes", %{t: t} do
    old = DateTime.add(DateTime.utc_now(), -8 * 86_400)
    send(@phone, @edge, sip("INVITE sip:1@#{t.sip_domain} SIP/2.0", "old", t.sip_domain), 0)
    Collector.flush()
    Repo.update_all(SipMessage, set: [at: old])
    send(@phone, @edge, sip("INVITE sip:1@#{t.sip_domain} SIP/2.0", "new", t.sip_domain), 0)
    Collector.flush()

    Repo.update_all(from(m in SipMessage, where: m.call_id == "new"),
      set: [at: DateTime.utc_now()]
    )

    assert Traces.prune() >= 1
    assert [%{call_id: "new"}] = stored()
  end

  test "a row of a tenant deleted meanwhile does not take the others with it", %{t: t} do
    gone = tenant_fixture()
    Collector.claim("c-gone", gone.id)
    Repo.delete!(gone)
    send(@phone, @edge, sip("INVITE sip:1@x SIP/2.0", "c-gone", "x"), 0)
    send(@phone, @edge, sip("INVITE sip:1@#{t.sip_domain} SIP/2.0", "c-ok", t.sip_domain), 1)
    Collector.flush()
    assert [%{call_id: "c-ok"}] = stored()
  end
end
