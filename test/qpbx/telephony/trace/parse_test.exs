defmodule QPBX.Telephony.Trace.ParseTest do
  use ExUnit.Case, async: true
  alias QPBX.Telephony.Trace.{Hep, Sip}

  @invite "INVITE sip:0521234567@acme.pbx.test SIP/2.0\r\n" <>
            "Via: SIP/2.0/UDP 198.51.100.7:5060;branch=z9hG4bK1\r\n" <>
            "From: \"Dana\" <sip:101@acme.pbx.test>;tag=1\r\n" <>
            "To: <sip:0521234567@acme.pbx.test>\r\n" <>
            "i: abc@198.51.100.7\r\n" <>
            "CSeq: 2 INVITE\r\n" <>
            ~s(Proxy-Authorization: Digest username="101-desk", realm="acme.pbx.test", nonce="n1", ) <>
            ~s(uri="sip:0521234567@acme.pbx.test", response="deadbeef", cnonce="c1"\r\n) <>
            "X-QPBX-Tenant: t-1\r\n" <>
            "Content-Length: 4\r\n\r\nv=0\n"

  test "HEP3 round trip: addresses, ports, time to the microsecond, payload" do
    at = ~U[2026-11-30 17:00:00.123456Z]

    bin =
      Hep.encode(%{
        src: {{198, 51, 100, 7}, 5060},
        dst: {{203, 0, 113, 5}, 5060},
        at: at,
        payload: @invite
      })

    assert {:ok,
            %{
              src: "198.51.100.7:5060",
              dst: "203.0.113.5:5060",
              proto: "udp",
              at: ^at,
              payload: @invite
            }} =
             Hep.decode(bin)

    # Kamailio marks a message on a TLS connection with 22.
    tls =
      Hep.encode(%{
        src: {{198, 51, 100, 7}, 40_000},
        dst: {{203, 0, 113, 5}, 5061},
        at: at,
        payload: @invite,
        proto: 22
      })

    assert {:ok, %{proto: "tls"}} = Hep.decode(tls)

    assert :error = Hep.decode("HEP3" <> <<0, 3>>)
    assert :error = Hep.decode("not hep")
  end

  test "SIP: first line, compact Call-ID, CSeq, hosts, the tenant header" do
    assert %{
             method: "INVITE",
             status: nil,
             call_id: "abc@198.51.100.7",
             cseq: "2",
             cseq_method: "INVITE",
             hosts: ["acme.pbx.test", "acme.pbx.test", "acme.pbx.test"],
             from_user: "101",
             tenant: "t-1"
           } = Sip.parse(@invite)

    assert %{
             method: nil,
             status: 407,
             reason: "Proxy Authentication Required",
             cseq_method: "INVITE"
           } =
             Sip.parse(
               "SIP/2.0 407 Proxy Authentication Required\r\nCall-ID: x\r\nCSeq: 1 INVITE\r\n\r\n"
             )

    assert :error = Sip.parse("SIP/2.0 200 OK\r\nCSeq: 1 INVITE\r\n\r\n")
    assert :error = Sip.parse("garbage")
  end

  test "redaction: digest secrets and Q-PBX's headers go, the user name and the body stay" do
    r = Sip.redact(@invite)
    refute r =~ "deadbeef" or r =~ ~s(nonce="n1") or r =~ "c1" or r =~ "X-QPBX"
    assert r =~ ~s(username="101-desk") and r =~ ~s(realm="acme.pbx.test")
    assert String.ends_with?(r, "\r\n\r\nv=0\n")
  end

  test "redaction: SRTP keys in the SDP are replaced, the rest of the line stays" do
    key = "WVNfX19zZW1jdGwgKCkgewkyMjA7fQp9CnVubGVz"
    body = "v=0\r\na=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:#{key}|2^20|1:4\r\n"
    r = Sip.redact("INVITE sip:1@x SIP/2.0\r\nCall-ID: c\r\n\r\n" <> body)
    refute r =~ key
    assert r =~ "a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:…|2^20|1:4\r\n"
  end
end
