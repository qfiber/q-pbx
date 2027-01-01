defmodule QPBX.Telephony.DiagnosisTest do
  use ExUnit.Case, async: true
  alias QPBX.Telephony.Diagnosis

  # Lanes: 0 the phone, 1 Q-PBX, 2 the carrier.
  @lanes [
    %{kind: :outside, address: "198.51.100.7:5060"},
    %{kind: :qpbx},
    %{kind: :outside, address: "203.0.113.9:5060"}
  ]
  @phone {:phone, "101"}
  @carrier {:carrier, "Bezeq"}

  defp leg(id, opts \\ []) do
    Map.merge(
      %{sip_call_id: id, billsec: 30, hangup_cause: "NORMAL_CLEARING", note: nil, facts: nil},
      Map.new(opts)
    )
  end

  defp facts(in_pkts, out_pkts, extra \\ %{}) do
    Map.merge(
      %{
        "rtp_audio_in_media_packet_count" => "#{in_pkts}",
        "rtp_audio_out_media_packet_count" => "#{out_pkts}",
        "read_codec" => "PCMA"
      },
      extra
    )
  end

  defp row(id, from, to, first, cseq \\ "INVITE") do
    {method, status} =
      case Integer.parse(first) do
        {s, _} -> {nil, s}
        :error -> {first, nil}
      end

    %{
      from: from,
      to: to,
      label: first,
      message: %{call_id: id, method: method, status: status, cseq_method: cseq, payload: first}
    }
  end

  defp hints(legs, rows, roles \\ %{"a" => @phone, "b" => @carrier}),
    do: Diagnosis.call(%{legs: legs, rows: rows, lanes: @lanes, roles: roles})

  defp keys(hs), do: Enum.map(hs, &{&1.level, &1.key, &1.party})

  test "one-way audio, behind a private address; nothing at all; NAT corrected; poor audio" do
    one_way = leg("a", facts: facts(0, 1500, %{"sdp_ip" => "192.168.1.20", "sdp_port" => "4000"}))

    assert [%{level: :problem, key: :one_way, party: @phone, args: %{private: true}}] =
             hints([one_way], [])

    assert [{:problem, :no_audio, @phone}] = keys(hints([leg("a", facts: facts(0, 0))], []))

    nat =
      facts(1500, 1500, %{
        "sdp_ip" => "10.0.0.5",
        "sdp_port" => "4000",
        "remote_media_ip" => "198.51.100.7",
        "remote_media_port" => "4000"
      })

    assert [{:info, :nat_corrected, @phone}] = keys(hints([leg("a", facts: nat)], []))

    bad = facts(1000, 1000, %{"rtp_audio_in_flaw_total" => "80", "rtp_audio_in_mos" => "3.1"})
    assert [{:warning, :poor_audio, @phone}] = keys(hints([leg("a", facts: bad)], []))

    # Not answered: no audio expected, no hint.
    assert [] = hints([leg("a", billsec: 0, facts: facts(0, 0))], [])
  end

  test "a call nobody replied to is not an unconfirmed answer (#108)" do
    dead = &leg(&1, billsec: 0, hangup_cause: "RECOVERY_ON_TIMER_EXPIRE")
    placed = [row("a", 0, 1, "INVITE"), row("a", 1, 0, "408 Request Timeout")]
    sent = [row("b", 1, 1, "INVITE")]

    # Never sent on to the carrier; sent and not answered.
    for rows <- [sent, [row("b", 1, 2, "INVITE")]] do
      assert [{:problem, :no_response, @carrier}] =
               keys(hints([dead.("a"), dead.("b")], placed ++ rows))
    end

    # Not known without the messages.
    assert [] = hints([dead.("b")], [])
  end

  test "the answer never confirmed (32-second drop); audio stopped" do
    rows = [row("a", 0, 1, "INVITE"), row("a", 1, 0, "200 OK")]
    dropped = leg("a", hangup_cause: "RECOVERY_ON_TIMER_EXPIRE")
    assert {:problem, :no_ack, @phone} in keys(hints([dropped], rows))

    # Seen in the ladder alone (FreeSWITCH said NORMAL_CLEARING); its silence is not repeated.
    silent = leg("a", facts: facts(0, 0))
    assert [{:problem, :no_ack, @phone}] = keys(hints([silent], rows))
    # The ACK to an earlier 407 challenge does not count; the one after the 200 OK does.
    challenged = [
      row("a", 0, 1, "INVITE"),
      row("a", 1, 0, "407 Proxy Authentication Required"),
      row("a", 0, 1, "ACK", "INVITE")
    ]

    assert [{:problem, :no_ack, @phone}] = keys(hints([silent], challenged ++ rows))
    acked = rows ++ [row("a", 0, 1, "ACK", "ACK")]
    refute {:problem, :no_ack, @phone} in keys(hints([leg("a")], acked))

    assert {:problem, :media_timeout, @phone} in keys(
             hints([leg("a", hangup_cause: "MEDIA_TIMEOUT")], [])
           )
  end

  test "carrier refusals by code; recovered by the next trunk is a warning; Q-PBX's own challenge is not one" do
    rows = [row("b", 1, 2, "INVITE"), row("b", 2, 1, "503 Service Unavailable")]

    assert [%{level: :problem, key: :refused_server, party: @carrier, args: %{status: 503}}] =
             hints([leg("b", billsec: 0)], rows)

    # Failover: the next trunk is another leg, which answered.
    next_trunk = [
      row("c", 1, 2, "INVITE"),
      row("c", 2, 1, "200 OK"),
      row("c", 1, 2, "ACK", "ACK")
    ]

    roles = %{"b" => @carrier, "c" => @carrier}

    assert [%{level: :warning, key: :refused_server, args: %{recovered: true}}] =
             hints([leg("b", billsec: 0), leg("c")], rows ++ next_trunk, roles)

    # Voicemail took the call: no next trunk, whether a phone or a carrier refused.
    voicemail = leg("a", leg: "a")
    refused = [row("b", 1, 2, "INVITE"), row("b", 2, 1, "488 Not Acceptable Here")]

    for {a, b} <- [{@phone, {:phone, "102"}}, {@carrier, @carrier}] do
      assert %{level: :warning, args: %{recovered: false}} =
               [voicemail, leg("b", billsec: 0)]
               |> hints(refused, %{"a" => a, "b" => b})
               |> Enum.find(&(&1.key == :refused_codec))
    end

    for {code, key} <- [
          {"404 Not Found", :refused_not_found},
          {"488 Not Acceptable Here", :refused_codec},
          {"407 Proxy Auth", :refused_auth},
          {"403 Forbidden", :refused_forbidden}
        ] do
      assert [%{key: ^key}] =
               hints([leg("b", billsec: 0)], [row("b", 1, 2, "INVITE"), row("b", 2, 1, code)])
    end

    assert [%{level: :info, key: :refused_busy}] =
             hints([leg("b", billsec: 0)], [
               row("b", 1, 2, "INVITE"),
               row("b", 2, 1, "486 Busy Here")
             ])

    challenge = [
      row("a", 0, 1, "INVITE"),
      row("a", 1, 0, "407 Proxy Authentication Required"),
      row("a", 0, 1, "ACK", "INVITE")
    ]

    refute Enum.any?(hints([leg("a", billsec: 0)], challenge), &(&1.key == :refused_auth))
  end

  test "a party that never answered; a password never sent; a wrong password; a dial rule" do
    assert [{:problem, :no_response, @carrier}] =
             keys(
               hints([leg("b", billsec: 0)], [row("b", 1, 2, "INVITE"), row("b", 1, 2, "INVITE")])
             )

    # A phone: named with the address it was tried at (stale after an address change).
    assert [%{key: :phone_no_response, party: @phone, args: %{address: "198.51.100.7:5060"}}] =
             hints([leg("a", billsec: 0)], [row("a", 1, 0, "INVITE"), row("a", 1, 0, "INVITE")])

    assert {:warning, :no_password, @phone} in keys(
             hints([leg("a", billsec: 0)], [
               row("a", 0, 1, "INVITE"),
               row("a", 1, 0, "407 Proxy Authentication Required")
             ])
           )

    auth = fn r ->
      put_in(r.message.payload, "INVITE\r\nProxy-Authorization: Digest username=\"101\"")
    end

    wrong = [
      row("a", 0, 1, "INVITE"),
      row("a", 1, 0, "407 Proxy Authentication Required"),
      auth.(row("a", 0, 1, "INVITE")),
      row("a", 1, 0, "407 Proxy Authentication Required")
    ]

    assert {:problem, :wrong_password, @phone} in keys(hints([leg("a", billsec: 0)], wrong))

    assert [%{key: :dial_rule, args: %{rule: "Abroad"}}] =
             hints([leg("a", billsec: 0, note: "dial rule: Abroad")], [])
  end

  describe "registrations" do
    defp reg(call, cseq, first, at, extra \\ "") do
      {method, status} =
        case Integer.parse(first) do
          {s, _} -> {nil, s}
          :error -> {"REGISTER", nil}
        end

      %{
        call_id: call,
        method: method,
        status: status,
        cseq_method: "REGISTER",
        src: "198.51.100.7:5060",
        at: DateTime.add(~U[2026-11-30 10:00:00Z], at),
        payload:
          "#{if method, do: "REGISTER sip:x SIP/2.0", else: "SIP/2.0 #{first}"}\r\nCSeq: #{cseq} REGISTER\r\nUser-Agent: Grandstream GXP\r\n#{extra}"
      }
    end

    @auth ~s(Authorization: Digest username="101-desk", realm="x"\r\n)

    test "challenge folded; registered with its lifetime; wrong password; unknown device; no answer; rate limited" do
      msgs = [
        reg("r", 1, "REGISTER", 0),
        reg("r", 1, "401 Unauthorized", 0),
        reg("r", 2, "REGISTER", 1, @auth),
        reg("r", 2, "200 OK", 1, "Contact: <sip:101-desk@198.51.100.7>;expires=300\r\n"),
        reg("r", 3, "REGISTER", 400, @auth),
        reg("r", 3, "401 Unauthorized", 400),
        reg("s", 1, "REGISTER", 500, "Authorization: Digest username=\"nobody\"\r\n"),
        reg("s", 1, "401 Unauthorized", 500),
        reg("t", 1, "REGISTER", 600),
        reg("u", 1, "REGISTER", 700),
        reg("u", 1, "503 Rate Limited", 700)
      ]

      assert [
               %{result: :rate_limited},
               %{result: :no_answer, from: "198.51.100.7:5060"},
               %{result: :unknown_device},
               %{result: :wrong_password},
               %{result: :registered, expires: 300, user_agent: "Grandstream GXP"}
             ] = Diagnosis.registrations(msgs, ["101-desk"])
    end

    test "state: registered until; expired when not renewed; failing" do
      ok = [%{result: :registered, at: ~U[2026-11-30 10:00:00Z], expires: 300}]
      assert %{state: :registered} = Diagnosis.registration_state(ok, ~U[2026-11-30 10:04:00Z])
      assert %{state: :expired} = Diagnosis.registration_state(ok, ~U[2026-11-30 10:06:00Z])

      assert %{state: :failing, result: :wrong_password, last_ok: ~U[2026-11-30 10:00:00Z]} =
               Diagnosis.registration_state(
                 [%{result: :wrong_password, at: ~U[2026-11-30 11:00:00Z]} | ok],
                 ~U[2026-11-30 11:00:00Z]
               )

      assert %{state: :unknown} = Diagnosis.registration_state([], ~U[2026-11-30 11:00:00Z])
    end
  end
end
