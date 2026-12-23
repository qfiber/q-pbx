defmodule QPBX.Telephony.Traces do
  @moduledoc """
  A call's SIP trace and media facts (troubleshooting): its legs (call records with their SIP
  Call-ID and FreeSWITCH's media facts), the SIP messages of those Call-IDs captured by
  `QPBX.Telephony.Trace.Collector`, laid out as a ladder, and the audio of each leg in plain
  numbers. Exports as text and pcap. Old messages are pruned per the plan's `sip_trace_days`.

  Views: `:tenant` (the tenant's side of Q-PBX: messages between Q-PBX and FreeSWITCH are
  left out and internal addresses masked) and `:platform` (everything, FreeSWITCH as its own
  lane).
  """
  import Ecto.Query
  alias QPBX.Core.Scope
  alias QPBX.Repo
  alias QPBX.Telephony.{Cache, CallPath, Cdr, Diagnosis}
  alias QPBX.Telephony.Trace.{Pcap, SipMessage}

  @default_days 7

  @doc """
  A call's trace: `%{call_id, legs, path, messages, lanes, rows}` or nil when the tenant has no such
  call (or its record is not in yet: records are written when a call ends).
  """
  def for_call(%Scope{} = scope, call_uuid) do
    with {:ok, uuid} <- Ecto.UUID.cast(call_uuid),
         [_ | _] = legs <- legs(scope, uuid) do
      ids = legs |> Enum.map(& &1.sip_call_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()
      view = if scope.kind == :platform, do: :platform, else: :tenant
      messages = messages(scope, legs, ids)
      ladder = ladder(messages, legs, view)
      Map.merge(%{call_id: uuid, legs: legs, view: view, path: path(scope, legs, uuid)}, ladder)
    else
      _ -> nil
    end
  end

  defp legs(%Scope{kind: :tenant, tenant_id: tid} = scope, uuid) do
    Scope.run(scope, fn ->
      Repo.all(
        from c in Cdr,
          where: c.tenant_id == ^tid and c.call_uuid == ^uuid,
          order_by: [c.leg, c.started_at]
      )
    end)
  end

  defp legs(%Scope{kind: :platform}, uuid),
    do: Repo.all(from c in Cdr, where: c.call_uuid == ^uuid, order_by: [c.leg, c.started_at])

  # The steps the call took (`QPBX.Telephony.Call.Trail`), of the tenant its legs are; none for a
  # call from before they were kept, or one the app did not see end.
  defp path(scope, legs, uuid) do
    tenants = for %{tenant_id: tid} when is_binary(tid) <- legs, uniq: true, do: tid

    query =
      from p in CallPath,
        where: p.call_uuid == ^uuid and p.tenant_id in ^tenants,
        select: p.steps

    Scope.run(scope, fn -> Repo.one(query) end) || []
  end

  defp messages(_scope, _legs, []), do: []

  defp messages(%Scope{kind: :tenant, tenant_id: tid} = scope, _legs, ids) do
    Scope.run(scope, fn ->
      Repo.all(
        from m in SipMessage, where: m.tenant_id == ^tid and m.call_id in ^ids, order_by: m.at
      )
    end)
  end

  # Platform admins see every tenant's: the call's Call-IDs are enough (a leg may have no tenant).
  defp messages(%Scope{kind: :platform}, _legs, ids),
    do: Repo.all(from m in SipMessage, where: m.call_id in ^ids, order_by: m.at)

  ## The ladder

  @doc """
  Lanes (`%{key, kind, label}`; kind `:outside`, `:qpbx`, `:freeswitch`) and rows (`%{at,
  offset_ms, from, to, label, message}`, `from`/`to` lane indexes). Pure but for trunk names.
  """
  def ladder(messages, legs, view) do
    # Kamailio mirrors some messages twice (the ACK it absorbs after a 407): shown once.
    messages = Enum.dedup_by(messages, &{&1.src, &1.dst, &1.payload})

    shown =
      if view == :tenant,
        do: Enum.reject(messages, &(inside?(&1.src) and inside?(&1.dst))),
        else: messages

    roles = roles(legs)
    keys = lane_keys(shown, view)

    lanes =
      Enum.map(keys, fn
        :qpbx -> %{key: :qpbx, kind: :qpbx, label: "Q-PBX"}
        :freeswitch -> %{key: :freeswitch, kind: :freeswitch, label: "FreeSWITCH"}
        ep -> %{key: ep, kind: :outside, label: outside_label(ep, shown, roles), address: ep}
      end)

    index = keys |> Enum.with_index() |> Map.new()
    t0 = shown |> List.first() |> then(&(&1 && &1.at))

    rows =
      for m <- shown do
        %{
          at: m.at,
          offset_ms: DateTime.diff(m.at, t0, :microsecond) / 1000,
          from: index[lane(m.src, view)],
          to: index[lane(m.dst, view)],
          label: label(m),
          message: m,
          text: if(view == :tenant, do: mask(m.payload), else: printable(m.payload))
        }
      end

    %{lanes: lanes, rows: rows, messages: shown, roles: roles}
  end

  # Q-PBX's own addresses: the loopback, the service addresses Kamailio listens on and a cell's
  # servers.
  defp inside?(ep),
    do:
      freeswitch?(ep) or ip(ep) == "127.0.0.1" or ip(ep) in service_ips() or
        ip(ep) in (telephony_config()[:cell_ips] || [])

  # Every media server's SIP (a cell: comma-separated).
  defp freeswitch?(ep) do
    (telephony_config()[:freeswitch] || "127.0.0.1")
    |> String.split(",", trim: true)
    |> Enum.any?(&(&1 <> ":5080" == ep))
  end

  defp telephony_config, do: Application.get_env(:qpbx, QPBX.Telephony, [])

  defp lane(ep, view) do
    cond do
      freeswitch?(ep) and view == :platform -> :freeswitch
      inside?(ep) -> :qpbx
      true -> ep
    end
  end

  # The first outside party (who started it) on the left, then Q-PBX (and FreeSWITCH), then
  # the other parties in the order they appear.
  defp lane_keys(messages, view) do
    outside =
      messages
      |> Enum.flat_map(&[&1.src, &1.dst])
      |> Enum.reject(&inside?/1)
      |> Enum.uniq()

    inner =
      if view == :platform and Enum.any?(messages, &(freeswitch?(&1.src) or freeswitch?(&1.dst))),
        do: [:qpbx, :freeswitch],
        else: [:qpbx]

    case outside do
      [] -> inner
      [first | rest] -> [first | inner] ++ rest
    end
  end

  # Call-ID => what the outside party of that leg is.
  defp roles(legs) do
    trunks = Cache.platform().trunks

    Map.new(legs, fn leg ->
      role =
        cond do
          leg.trunk_id && trunks[leg.trunk_id] -> {:carrier, trunks[leg.trunk_id].name}
          leg.trunk_id -> {:carrier, nil}
          leg.leg == "a" -> {:phone, leg.caller_number}
          true -> {:phone, leg.destination}
        end

      {leg.sip_call_id, role}
    end)
  rescue
    _ -> %{}
  end

  defp outside_label(ep, messages, roles) do
    role =
      Enum.find_value(messages, fn m -> ep in [m.src, m.dst] && roles[m.call_id] end)

    case role do
      {:carrier, name} -> {:carrier, name}
      {:phone, who} -> {:phone, who}
      _ -> {:other, nil}
    end
  end

  defp label(%{method: m}) when is_binary(m), do: m
  defp label(%{status: s, payload: p}), do: "#{s} #{reason(p)}" |> String.trim()

  defp reason(payload) do
    case Regex.run(~r/\ASIP\/2\.0 \d{3} ([^\r\n]*)/, payload) do
      [_, r] -> r
      _ -> ""
    end
  end

  defp printable(payload), do: if(String.valid?(payload), do: payload, else: "(not text)")

  # Internal addresses do not leave the platform.
  defp mask(payload),
    do:
      payload
      |> printable()
      |> String.replace(~r/127\.0\.0\.1(:\d+)?/, "q-pbx.internal")

  defp ip("[" <> rest), do: rest |> String.split("]") |> hd()
  defp ip(ep), do: ep |> String.split(":") |> hd()

  defp service_ips, do: Application.get_env(:qpbx, QPBX.Telephony.Service, [])[:ips] || []

  ## Audio

  @doc """
  A leg's audio in plain numbers from its media facts: `%{in, out, codec, announced, actual,
  corrected, timed_out}` (`in`: received from the other side, `out`: sent to it), or nil when
  the leg had no media.
  """
  def audio(%{facts: f}) when is_map(f) and map_size(f) > 0 do
    received = int(f["rtp_audio_in_media_packet_count"] || f["rtp_audio_in_packet_count"])

    if is_nil(received) and is_nil(f["read_codec"]) do
      nil
    else
      announced = join(f["sdp_ip"], f["sdp_port"])
      actual = join(f["remote_media_ip"], f["remote_media_port"])

      %{
        in: incoming(f, received),
        out: %{
          packets: int(f["rtp_audio_out_media_packet_count"] || f["rtp_audio_out_packet_count"])
        },
        codec: f["read_codec"] || f["rtp_use_codec_name"],
        announced: announced,
        actual: actual,
        corrected: announced != nil and actual != nil and announced != actual
      }
    end
  end

  def audio(_), do: nil

  # Quality figures mean something only when audio arrived.
  defp incoming(_f, received) when not is_integer(received) or received == 0,
    do: %{packets: received, lost: nil, loss_pct: nil, jitter_ms: nil, mos: nil}

  defp incoming(f, received) do
    # Gaps in the packets' sequence numbers (FreeSWITCH's MOS is computed from them).
    lost = int(f["rtp_audio_in_flaw_total"])

    %{
      packets: received,
      lost: lost,
      loss_pct: loss(received, lost),
      jitter_ms: float(f["rtp_audio_in_jitter_max_variance"]),
      mos: float(f["rtp_audio_in_mos"])
    }
  end

  defp join(nil, _), do: nil
  defp join(ip, nil), do: ip
  defp join(ip, port), do: "#{ip}:#{port}"

  defp loss(nil, _), do: nil
  defp loss(_, nil), do: nil

  defp loss(received, lost) when received + lost > 0,
    do: Float.round(lost * 100 / (received + lost), 1)

  defp loss(_, _), do: 0.0

  defp int(nil), do: nil

  defp int(v) do
    case Integer.parse(to_string(v)) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp float(nil), do: nil

  defp float(v) do
    case Float.parse(to_string(v)) do
      {f, _} -> Float.round(f, 2)
      :error -> nil
    end
  end

  ## Exports

  @doc """
  The trace as text, one message after another with its time, transport and addresses, headed by
  `product` (the reader's name for us, `QPBX.Core.brand/1`).
  """
  def to_text(%{rows: rows, call_id: id, view: view}, product) do
    header = "#{product} SIP trace of call #{id}\n\n"

    body =
      Enum.map_join(rows, "\n", fn r ->
        m = r.message
        {src, dst} = if view == :tenant, do: {mask(m.src), mask(m.dst)}, else: {m.src, m.dst}

        "----- #{Calendar.strftime(m.at, "%Y-%m-%d %H:%M:%S.%f")} UTC  +#{:erlang.float_to_binary(r.offset_ms / 1000, decimals: 3)} s  " <>
          "#{m.proto} #{src} -> #{dst}\n#{r.text}\n"
      end)

    header <> body
  end

  @doc "The trace as a pcap file (raw IP, each message one UDP packet), for Wireshark or a carrier."
  def to_pcap(%{rows: rows}), do: Pcap.build(Enum.map(rows, &{&1.message, &1.text}))

  ## Registrations

  @doc """
  A device's registration history (`QPBX.Telephony.Diagnosis.registrations/2`) from the
  REGISTER messages kept for its login: `%{attempts, state}`, newest attempts first (at most
  `limit`).
  """
  def registrations(%Scope{kind: :tenant, tenant_id: tid} = scope, username, limit \\ 50) do
    messages =
      Scope.run(scope, fn ->
        Repo.all(
          from m in SipMessage,
            where:
              m.tenant_id == ^tid and m.from_user == ^username and
                (m.method == "REGISTER" or m.cseq_method == "REGISTER"),
            order_by: [desc: m.at],
            limit: ^(limit * 4)
        )
      end)

    known =
      Cache.logins(Cache.tenant(tid))

    attempts = messages |> Diagnosis.registrations(known) |> Enum.take(limit)
    %{attempts: attempts, state: Diagnosis.registration_state(attempts, DateTime.utc_now())}
  end

  ## Retention

  @doc "Deletes messages older than each tenant's `sip_trace_days` (7 when not set)."
  def prune do
    for t <- QPBX.Core.list_tenants() do
      days = QPBX.Core.effective_limits(t)[:sip_trace_days] || @default_days
      cutoff = DateTime.add(DateTime.utc_now(), -days * 86_400)

      {n, _} =
        Repo.delete_all(from m in SipMessage, where: m.tenant_id == ^t.id and m.at < ^cutoff)

      n
    end
    |> Enum.sum()
  end
end
