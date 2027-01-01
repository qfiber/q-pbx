defmodule QPBX.Telephony.Diagnosis do
  @moduledoc """
  What went wrong, in plain language (troubleshooting). Pure rules over a call's trace
  (`QPBX.Telephony.Traces.for_call/2`) and over a device's REGISTER messages. A hint is
  `%{level, key, party, args}`: `level` `:problem`, `:warning` or `:info`; `key` names the
  explanation (the portal words it, so it can be translated); `party` who it is about
  (`{:phone, number}`, `{:carrier, name}` or nil); `args` the numbers or addresses it quotes.

  Call hints: one-way audio, no audio at all, behind NAT (corrected), poor audio, the answer
  never confirmed (no ACK: the 32-second drop), audio stopped (media timeout), refusals by a
  phone or a carrier (by SIP code), a party that never answered, a password never sent or
  wrong, a dial rule. Registration: each attempt's result (registered, wrong password, unknown
  device, refused, rate limited, no answer) and whether the registration has run out.
  """
  alias QPBX.Telephony.Traces

  @levels %{problem: 0, warning: 1, info: 2}

  ## Calls

  @doc "The hints for a call's trace, the most serious first."
  def call(%{legs: legs, rows: rows} = trace) do
    roles = Map.get(trace, :roles, %{})
    # Q-PBX's own lanes (and FreeSWITCH's): what they send is not a party's answer.
    inside = for {l, i} <- Enum.with_index(trace.lanes), l.kind != :outside, do: i
    addresses = for {l, i} <- Enum.with_index(trace.lanes), into: %{}, do: {i, l[:address]}

    # The call as a whole was answered, or by another trunk (a carrier's refusal then was recovered by failover).
    answered = %{
      any: Enum.any?(legs, &answered?/1),
      trunk: Enum.any?(legs, &(answered?(&1) and out_by_trunk?(&1, roles)))
    }

    legs
    |> Enum.flat_map(fn leg ->
      party = roles[leg.sip_call_id]
      leg_rows = Enum.filter(rows, &(&1.message.call_id == leg.sip_call_id))
      leg_hints(leg, party, Traces.audio(leg), leg_rows, {inside, answered, addresses})
    end)
    |> Enum.uniq_by(&{&1.key, &1.party})
    |> Enum.sort_by(&@levels[&1.level])
  end

  defp answered?(leg), do: (leg.billsec || 0) > 0

  defp out_by_trunk?(leg, roles),
    do: match?({:carrier, _}, roles[leg.sip_call_id]) and Map.get(leg, :leg) != "a"

  defp leg_hints(leg, party, audio, rows, {inside, answered, addresses}) do
    answered_leg = answered?(leg)
    no_ack = ack_hint(leg, party, rows, inside, answered_leg)

    [
      rule_note(leg),
      # Without the ACK the call was doomed: its silence is a symptom, not a second problem.
      if(answered_leg and is_nil(no_ack), do: audio_hints(audio, party, leg), else: []),
      no_ack,
      if(not answered_leg, do: reply_hint(leg, party, rows, inside)),
      timeout_hint(leg, party),
      refusals(rows, party, inside, answered),
      silence(rows, party, inside, addresses),
      auth_hints(rows, party, inside)
    ]
    |> List.flatten()
    |> Enum.reject(&is_nil/1)
  end

  defp hint(level, key, party, args \\ %{}),
    do: %{level: level, key: key, party: party, args: args}

  defp rule_note(%{note: "dial rule: " <> rule}), do: hint(:info, :dial_rule, nil, %{rule: rule})
  defp rule_note(_), do: nil

  defp audio_hints(nil, _party, _leg), do: []

  defp audio_hints(a, party, leg) do
    [silent(a, party, leg), nat(a, party), poor(a, party)]
  end

  defp silent(%{in: %{packets: 0}, out: %{packets: out}} = a, party, _leg)
       when is_integer(out) and out > 0,
       do:
         hint(:problem, :one_way, party, %{announced: a.announced, private: private?(a.announced)})

  defp silent(%{in: %{packets: 0}, out: %{packets: 0}}, party, leg),
    do: if((leg.billsec || 0) > 2, do: hint(:problem, :no_audio, party))

  defp silent(_, _, _), do: nil

  defp nat(%{corrected: true, in: %{packets: p}} = a, party) when is_integer(p) and p > 0,
    do:
      if(private?(a.announced),
        do: hint(:info, :nat_corrected, party, %{announced: a.announced, actual: a.actual})
      )

  defp nat(_, _), do: nil

  @doc "Whether a leg's audio (`QPBX.Telephony.Traces.audio/1`) was poor: loss 3% or more, or MOS under 3.6."
  def poor_audio?(%{in: %{packets: p, loss_pct: loss, mos: mos}}) when is_integer(p) and p > 0,
    do: (loss || 0) >= 3.0 or (mos || 5) < 3.6

  def poor_audio?(_), do: false

  defp poor(%{in: %{packets: p, loss_pct: loss, mos: mos}} = a, party)
       when is_integer(p) and p > 0 do
    if poor_audio?(a),
      do: hint(:warning, :poor_audio, party, %{loss: loss, mos: mos})
  end

  defp poor(_, _), do: nil

  # The answer (200 OK) Q-PBX sent to a party never acknowledged by it (no ACK): the call
  # ends about 32 seconds later. FreeSWITCH may also say so (RECOVERY_ON_TIMER_EXPIRE).
  defp ack_hint(leg, party, rows, inside, answered) do
    indexed = Enum.with_index(rows)

    # Where the first 200 OK to each outside party was sent, and whether an ACK from that party
    # came after it (an ACK to an earlier 407 challenge does not count).
    unacked =
      indexed
      |> Enum.filter(fn {r, _} ->
        r.message.status == 200 and r.message.cseq_method == "INVITE" and r.from in inside and
          r.to not in inside
      end)
      |> Enum.uniq_by(fn {r, _} -> r.to end)
      |> Enum.any?(fn {ok, at} ->
        not Enum.any?(indexed, fn {r, i} ->
          i > at and r.message.method == "ACK" and r.from == ok.to
        end)
      end)

    if (answered and leg.hangup_cause == "RECOVERY_ON_TIMER_EXPIRE") or unacked,
      do: hint(:problem, :no_ack, party)
  end

  # The same cause on a leg never answered whose messages never left Q-PBX (an address it could not
  # send to). One that was sent and got no answer: `silence/4`.
  defp reply_hint(%{hangup_cause: "RECOVERY_ON_TIMER_EXPIRE"}, party, [_ | _] = rows, inside),
    do:
      if(Enum.all?(rows, &(&1.from in inside and &1.to in inside)),
        do: hint(:problem, :no_response, party)
      )

  defp reply_hint(_leg, _party, _rows, _inside), do: nil

  defp timeout_hint(%{hangup_cause: "MEDIA_TIMEOUT"}, party),
    do: hint(:problem, :media_timeout, party)

  defp timeout_hint(_, _), do: nil

  # Final answers to an INVITE from an outside party (a phone or a carrier).
  defp refusals(rows, party, inside, answered) do
    for r <- rows,
        r.from not in inside,
        refused?(r.message),
        key = refusal_key(r.message.status, party),
        do: refusal(key, r, party, answered)
  end

  defp refused?(%{status: s, cseq_method: "INVITE"}) when is_integer(s), do: s >= 400 and s != 487
  defp refused?(_), do: false

  defp refusal(key, r, party, answered) do
    s = r.message.status

    level =
      cond do
        s == 486 -> :info
        answered.any -> :warning
        true -> :problem
      end

    recovered = answered.trunk and match?({:carrier, _}, party)
    hint(level, key, party, %{status: s, reason: r.label, recovered: recovered})
  end

  defp refusal_key(403, _), do: :refused_forbidden
  defp refusal_key(404, _), do: :refused_not_found
  defp refusal_key(408, _), do: :refused_timeout
  defp refusal_key(480, _), do: :refused_unavailable
  defp refusal_key(484, _), do: :refused_incomplete
  defp refusal_key(486, _), do: :refused_busy
  defp refusal_key(488, _), do: :refused_codec
  defp refusal_key(603, _), do: :refused_declined
  defp refusal_key(s, {:carrier, _}) when s in [401, 407], do: :refused_auth
  defp refusal_key(s, _) when s in [401, 407], do: nil
  defp refusal_key(s, _) when s >= 500, do: :refused_server
  defp refusal_key(_, _), do: :refused_other

  # Q-PBX sent an INVITE to a party that never answered anything. A phone: at the address it
  # registered from, which may be stale (the office's internet address changed).
  defp silence(rows, party, inside, addresses) do
    sent =
      for r <- rows,
          r.message.method == "INVITE",
          r.from in inside and r.to not in inside,
          uniq: true,
          do: r.to

    answered =
      for r <- rows, r.message.status, r.message.cseq_method == "INVITE", uniq: true, do: r.from

    case {Enum.find(sent, &(&1 not in answered)), party} do
      {nil, _} ->
        nil

      {lane, {:phone, _}} ->
        hint(:problem, :phone_no_response, party, %{address: addresses[lane]})

      _ ->
        hint(:problem, :no_response, party)
    end
  end

  # A phone challenged for its password: never sent it, or sent a wrong one.
  defp auth_hints(rows, party, inside) do
    invites =
      for r <- rows, r.message.method == "INVITE", r.from not in inside, r.to in inside, do: r

    with_auth = Enum.count(invites, &(&1.message.payload =~ ~r/^Proxy-Authorization:/mi))
    challenges = Enum.count(rows, &challenge?(&1, inside))
    auth_hint(challenges, with_auth, length(invites), party)
  end

  defp challenge?(%{message: %{status: s, cseq_method: "INVITE"}, from: from}, inside),
    do: s in [401, 407] and from in inside

  defp challenge?(_, _), do: false

  defp auth_hint(0, _with_auth, _invites, _party), do: nil

  defp auth_hint(c, w, _i, party) when w > 0 and c >= 2,
    do: hint(:problem, :wrong_password, party)

  defp auth_hint(_c, 0, 1, party), do: hint(:warning, :no_password, party)
  defp auth_hint(_, _, _, _), do: nil

  @doc ~s[Whether an address ("ip" or "ip:port") is private, loopback or link-local.]
  def private?(nil), do: false

  def private?(address) do
    ip = address |> String.split(":") |> hd()

    case :inet.parse_address(String.to_charlist(ip)) do
      {:ok, {10, _, _, _}} -> true
      {:ok, {172, b, _, _}} when b in 16..31 -> true
      {:ok, {192, 168, _, _}} -> true
      {:ok, {100, b, _, _}} when b in 64..127 -> true
      {:ok, {169, 254, _, _}} -> true
      _ -> false
    end
  end

  ## Registrations

  @doc """
  A device's REGISTER attempts, newest first: `%{at, from, user_agent, result, expires}`.
  `result`: `:registered`, `:unregistered`, `:wrong_password`, `:unknown_device`, `:forbidden`,
  `:rate_limited`, `{:refused, code, reason}` or `:no_answer`. Q-PBX's challenges (the first
  401 a phone gets) are a normal step and are folded into the attempt that follows.
  `known_users`: the tenant's device logins (an unknown one is "unknown device").
  """
  def registrations(messages, known_users) do
    messages
    |> Enum.filter(&("REGISTER" in [&1.method, &1.cseq_method]))
    |> Enum.group_by(&{&1.call_id, cseq(&1)})
    |> Enum.map(fn {_, msgs} -> attempt(Enum.sort_by(msgs, & &1.at, DateTime), known_users) end)
    |> Enum.reject(&(is_nil(&1) or &1.result == :challenged))
    |> Enum.sort_by(& &1.at, {:desc, DateTime})
  end

  defp cseq(m) do
    case Regex.run(~r/^CSeq:\s*(\d+)/mi, m.payload) do
      [_, n] -> n
      _ -> nil
    end
  end

  defp attempt(msgs, known) do
    case Enum.find(msgs, &(&1.method == "REGISTER")) do
      nil ->
        nil

      req ->
        final = msgs |> Enum.filter(&(is_integer(&1.status) and &1.status >= 200)) |> List.last()

        %{
          at: req.at,
          from: req.src,
          user_agent: header(req.payload, "User-Agent"),
          result: result(req, final, known),
          expires: final && final.status == 200 && expires(final.payload, req.payload)
        }
    end
  end

  defp result(_req, nil, _known), do: :no_answer

  defp result(req, %{status: 200} = final, _known),
    do: if(expires(final.payload, req.payload) == 0, do: :unregistered, else: :registered)

  defp result(req, %{status: s}, known) when s in [401, 407] do
    case auth_user(req.payload) do
      nil -> :challenged
      user -> if(user in known, do: :wrong_password, else: :unknown_device)
    end
  end

  defp result(_req, %{status: 403}, _), do: :forbidden

  defp result(_req, %{status: 503, payload: p}, _),
    do: if(p =~ "Rate Limited", do: :rate_limited, else: refused(503, p))

  defp result(_req, %{status: s, payload: p}, _), do: refused(s, p)

  defp refused(s, payload) do
    reason =
      case Regex.run(~r/\ASIP\/2\.0 \d{3} ([^\r\n]*)/, payload) do
        [_, r] -> r
        _ -> ""
      end

    {:refused, s, reason}
  end

  defp auth_user(payload) do
    case Regex.run(~r/^(?:Proxy-)?Authorization:.*?username="([^"]*)"/mi, payload) do
      [_, u] -> u
      _ -> nil
    end
  end

  # The registration's lifetime: the Contact's expires in the answer, else its Expires header,
  # else the request's.
  defp expires(answer, request) do
    Enum.find_value([answer, request], fn p ->
      case Regex.run(~r/;expires=(\d+)/i, p) || Regex.run(~r/^Expires:\s*(\d+)/mi, p) do
        [_, n] -> String.to_integer(n)
        _ -> nil
      end
    end)
  end

  defp header(payload, name) do
    case Regex.run(~r/^#{name}:\s*([^\r\n]+)/mi, payload) do
      [_, v] -> String.slice(v, 0, 120)
      _ -> nil
    end
  end

  @doc """
  The device's state from its attempts (newest first): `:registered` (until `until`),
  `:expired` (the last registration ran out: the phone stopped renewing), `:failing` (the
  newest attempt failed), `:unregistered`, or `:unknown` (no attempts kept).
  """
  def registration_state([], _now), do: %{state: :unknown}

  def registration_state([latest | _] = attempts, now) do
    case latest.result do
      :registered ->
        until = DateTime.add(latest.at, latest.expires || 3600)

        if DateTime.compare(until, now) == :gt,
          do: %{state: :registered, until: until},
          else: %{state: :expired, since: until}

      :unregistered ->
        %{state: :unregistered, at: latest.at}

      _ ->
        last_ok = Enum.find(attempts, &(&1.result == :registered))
        %{state: :failing, result: latest.result, last_ok: last_ok && last_ok.at}
    end
  end
end
