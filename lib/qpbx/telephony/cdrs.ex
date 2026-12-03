defmodule QPBX.Telephony.Cdrs do
  @moduledoc """
  Call detail records. FreeSWITCH writes every leg as JSON into the spool (`mod_json_cdr`);
  `CdrImporter` turns batches of them into `cdrs` rows here and rolls a-legs up into
  `usage_daily`. The call process tags the a-leg (and, exported, its b-legs) with `qpbx_*`
  variables so a row shows the tenant, the direction and extension numbers rather than device
  logins; trunk legs carry their trunk.
  """
  import Ecto.Query
  alias QPBX.Core.Scope
  alias QPBX.Repo
  alias QPBX.Telephony.Cdr

  @directions ~w(inbound outbound internal)
  def directions, do: @directions

  ## From FreeSWITCH

  @doc """
  The applications that tag a call's a-leg for its CDR when it starts (`export` reaches the
  b-legs too): tenant, shown caller, dialed destination, direction (inbound from a carrier,
  else internal until a carrier is dialed).
  """
  def tags(call, tenant_id, caller) do
    direction = if call.source == :trunk, do: "inbound", else: "internal"

    [
      tenant_id && {"export", "qpbx_tenant=#{tenant_id}"},
      caller && {"export", "qpbx_caller=#{clean(caller)}"},
      {"set", "qpbx_destination=#{clean(call.destination)}"},
      {"export", "qpbx_direction=#{direction}"}
    ]
    |> Enum.filter(& &1)
  end

  # Values go into FreeSWITCH applications' arguments: nothing that could split them.
  defp clean(v), do: v |> to_string() |> String.replace(~r/[^\w+*#@.\-]/u, "")

  @doc """
  The row for one spooled leg (decoded JSON), or `:skip` for legs that are not calls of their
  own (the echo test's loopback channels).
  """
  def from_json(%{"variables" => v}) do
    v = Map.new(v, fn {k, val} -> {k, URI.decode(to_string(val))} end)

    # Loopback channels (the echo test) and anything without its ids are not calls of their own.
    if String.starts_with?(v["channel_name"] || "", "loopback/") or is_nil(uuid(v["uuid"])),
      do: :skip,
      else: row(v)
  end

  def from_json(_), do: :skip

  # What the leg's media and signalling did (troubleshooting): FreeSWITCH's RTP counters, the
  # codecs, the address the other side announced in its SDP against the one audio came from,
  # and how the SIP side ended. Strings, as FreeSWITCH gives them; nil when there are none.
  @fact_keys ~w(read_codec write_codec remote_media_ip remote_media_port remote_audio_media_flow
                local_media_ip local_media_port sip_hangup_disposition sip_term_status
                sip_invite_failure_status sip_invite_failure_phrase sip_received_ip
                sip_received_port sip_network_ip sip_network_port hangup_cause
                last_bridge_hangup_cause rtp_use_codec_name)

  defp facts(v) do
    sdp = v["switch_r_sdp"] || ""

    announced =
      %{
        "sdp_ip" => capture(~r/^c=IN IP[46] (\S+)/m, sdp),
        "sdp_port" => capture(~r/^m=audio (\d+)/m, sdp)
      }

    v
    |> Enum.filter(fn {k, _} -> k in @fact_keys or String.starts_with?(k, "rtp_audio_") end)
    |> Map.new()
    |> Map.merge(announced)
    |> Map.reject(fn {_, val} -> val in [nil, ""] end)
    |> then(&if(&1 == %{}, do: nil, else: &1))
  end

  defp capture(re, text) do
    case Regex.run(re, text) do
      [_, x] -> x
      _ -> nil
    end
  end

  defp row(v) do
    leg = if v["direction"] == "outbound", do: "b", else: "a"
    now = DateTime.truncate(DateTime.utc_now(), :second)
    started = epoch(v["start_epoch"]) || now
    answered = epoch(v["answer_epoch"])
    billsec = int(v["billsec"])

    %{
      tenant_id: uuid(v["qpbx_tenant"] || v["sip_h_X-QPBX-Tenant"]),
      leg_uuid: v["uuid"],
      # A b-leg's own call_uuid is not its call's: the a-leg that placed it is.
      call_uuid: uuid(v["originating_leg_uuid"]) || uuid(v["call_uuid"]) || v["uuid"],
      leg: leg,
      direction: direction(v, leg),
      caller_number: pick(v, ~w(qpbx_caller caller_id_number origination_caller_id_number)),
      caller_name: pick(v, ~w(caller_id_name origination_caller_id_name)),
      destination: pick(v, ~w(qpbx_callee qpbx_destination destination_number dialed_user)),
      trunk_id: uuid(v["qpbx_trunk_id"] || if(leg == "a", do: v["sip_h_X-QPBX-Trunk"])),
      started_at: started,
      answered_at: answered,
      ended_at: epoch(v["end_epoch"]) || started,
      duration: int(v["duration"]),
      billsec: billsec,
      hangup_cause: v["hangup_cause"],
      note: v["qpbx_note"],
      sip_call_id: v["sip_call_id"],
      facts: facts(v),
      disposition: disposition(answered, billsec, v["hangup_cause"])
    }
  end

  defp pick(v, keys), do: Enum.find_value(keys, &v[&1])

  defp direction(v, leg) do
    cond do
      v["qpbx_direction"] in @directions -> v["qpbx_direction"]
      leg == "a" and v["sip_h_X-QPBX-Source"] == "trunk" -> "inbound"
      true -> "internal"
    end
  end

  defp disposition(answered, billsec, cause) do
    cond do
      answered || billsec > 0 ->
        "answered"

      cause in ~w(USER_BUSY CALL_REJECTED) ->
        "busy"

      # LOSE_RACE: another phone of a ring group answered first; PICKED_OFF: taken by call pickup.
      cause in ~w(NO_ANSWER NO_USER_RESPONSE ORIGINATOR_CANCEL ALLOTTED_TIMEOUT LOSE_RACE
                  PICKED_OFF) ->
        "no_answer"

      true ->
        "failed"
    end
  end

  defp epoch(s) do
    case int(s) do
      0 -> nil
      n -> DateTime.from_unix!(n)
    end
  end

  defp int(nil), do: 0

  defp int(s) do
    case Integer.parse(s) do
      {n, _} -> n
      :error -> 0
    end
  end

  defp uuid(nil), do: nil

  defp uuid(s) do
    case Ecto.UUID.cast(s) do
      {:ok, u} -> u
      :error -> nil
    end
  end

  @record_fields [
    :tenant_id,
    :leg,
    :call_uuid,
    :direction,
    :caller_number,
    :caller_name,
    :destination,
    :trunk_id,
    :started_at,
    :answered_at,
    :ended_at,
    :duration,
    :billsec,
    :disposition,
    :hangup_cause,
    :note
  ]

  @doc """
  Stores a batch (legs already stored are skipped, so a re-import is harmless), rolls the new
  a-legs up into `usage_daily` and, once stored, announces each new call (`CallRecorded`).
  `timezones`: tenant id => time zone. Returns the number stored.
  """
  def insert_batch([], _timezones), do: 0

  def insert_batch(rows, timezones) do
    {:ok, {n, calls}} =
      Repo.transaction(fn ->
        {n, inserted} =
          Repo.insert_all(Cdr, rows,
            on_conflict: :nothing,
            conflict_target: :leg_uuid,
            returning: @record_fields
          )

        calls = for %{leg: "a", tenant_id: tid} = c <- inserted, tid != nil, do: c
        Enum.each(calls, &roll_up(&1, timezones[&1.tenant_id]))
        {n, calls}
      end)

    Enum.each(calls, &announce/1)
    n
  end

  defp announce(c) do
    QPBX.Events.publish(%QPBX.Events.CallRecorded{
      tenant_id: c.tenant_id,
      call_id: c.call_uuid,
      direction: c.direction,
      caller_number: c.caller_number,
      caller_name: c.caller_name,
      destination: c.destination,
      trunk_id: c.trunk_id,
      started_at: c.started_at,
      answered_at: c.answered_at,
      ended_at: c.ended_at,
      duration: c.duration,
      billsec: c.billsec,
      disposition: c.disposition,
      hangup_cause: c.hangup_cause,
      note: c.note
    })
  end

  defp roll_up(c, timezone) do
    answered = if c.disposition == "answered", do: 1, else: 0

    Repo.insert_all(
      "usage_daily",
      [
        %{
          tenant_id: Ecto.UUID.dump!(c.tenant_id),
          day: local_day(c.started_at, timezone),
          direction: c.direction,
          calls: 1,
          answered: answered,
          seconds: c.billsec
        }
      ],
      on_conflict: [inc: [calls: 1, answered: answered, seconds: c.billsec]],
      conflict_target: [:tenant_id, :day, :direction]
    )
  end

  defp local_day(at, nil), do: DateTime.to_date(at)

  defp local_day(at, tz) do
    case DateTime.shift_zone(at, tz) do
      {:ok, l} -> DateTime.to_date(l)
      _ -> DateTime.to_date(at)
    end
  end

  ## For tenant admins

  @doc """
  The tenant's legs, newest first. Filters (all optional): `from`, `to` (dates, the tenant's
  time zone), `number` (part of the caller or destination), `direction`, `disposition`, `leg`
  ("a" by default: one row per call; "all"). Options: `limit`, `offset`, `before:
  {started_at, id}` (the rows after that one, for keyset paging).
  """
  def search(%Scope{kind: :tenant, tenant_id: tid} = scope, filters, timezone, opts \\ []) do
    Scope.run(scope, fn -> Repo.all(query(tid, filters, timezone, opts)) end)
  end

  @doc "Runs `fun` with a stream of every matching leg (for CSV export), oldest first."
  def stream(%Scope{kind: :tenant, tenant_id: tid} = scope, filters, timezone, fun) do
    Scope.run(scope, fn ->
      q =
        query(tid, filters, timezone, [])
        |> exclude(:order_by)
        |> exclude(:limit)
        |> order_by(asc: :started_at)

      fun.(Repo.stream(q, max_rows: 500))
    end)
  end

  @doc "Daily totals: `[%{day, direction, calls, answered, seconds}]`, newest first."
  def usage_daily(%Scope{kind: :tenant, tenant_id: tid} = scope, days \\ 31) do
    since = Date.add(Date.utc_today(), -days)

    Scope.run(scope, fn ->
      Repo.all(
        from u in "usage_daily",
          where: u.tenant_id == type(^tid, :binary_id) and u.day >= ^since,
          order_by: [desc: u.day, asc: u.direction],
          select: %{
            day: u.day,
            direction: u.direction,
            calls: u.calls,
            answered: u.answered,
            seconds: u.seconds
          }
      )
    end)
  end

  defp query(tid, f, tz, opts) do
    filtered = filters(from(c in Cdr, as: :cdr, where: c.tenant_id == ^tid), f, tz)

    base =
      case f["extension"] do
        n when is_binary(n) and n != "" ->
          # One extension's calls: it called (its a-leg) or was rung (a leg to it), one row a
          # call (the a-leg when there is one).
          mine =
            where(filtered, [c], (c.leg == "a" and c.caller_number == ^n) or c.destination == ^n)

          from(
            c in subquery(
              from(c in mine, distinct: c.call_uuid, order_by: [c.call_uuid, asc: c.leg])
            )
          )

        _ ->
          if f["leg"] == "all", do: filtered, else: where(filtered, [c], c.leg == "a")
      end

    q =
      from c in base,
        order_by: [desc: c.started_at, desc: c.id],
        limit: ^Keyword.get(opts, :limit, 50),
        offset: ^Keyword.get(opts, :offset, 0)

    # Keyset paging (the API): rows after the last one of the previous page.
    case opts[:before] do
      {at, id} ->
        where(q, [c], fragment("(?, ?) < (?, ?)", c.started_at, c.id, ^at, type(^id, :binary_id)))

      nil ->
        q
    end
  end

  defp filters(q, f, tz) do
    q = if d = date(f["from"]), do: where(q, [c], c.started_at >= ^day_start(d, tz)), else: q

    q =
      if d = date(f["to"]),
        do: where(q, [c], c.started_at < ^day_start(Date.add(d, 1), tz)),
        else: q

    q =
      if f["direction"] in @directions, do: where(q, [c], c.direction == ^f["direction"]), else: q

    q =
      if f["disposition"] in ~w(answered busy no_answer failed),
        do: where(q, [c], c.disposition == ^f["disposition"]),
        else: q

    q = if f["problems"] in ["1", "true", true], do: problems(q), else: q

    case digits(f["number"]) do
      "" ->
        q

      n ->
        like = "%" <> n <> "%"
        where(q, [c], like(c.caller_number, ^like) or like(c.destination, ^like))
    end
  end

  # Calls with a problem (troubleshooting): a leg that failed, ended by a media timeout or an
  # answer never confirmed, or was answered but received no audio at all.
  @problem_causes ~w(MEDIA_TIMEOUT RECOVERY_ON_TIMER_EXPIRE INCOMPATIBLE_DESTINATION
                     NETWORK_OUT_OF_ORDER DESTINATION_OUT_OF_ORDER)

  defp problems(q) do
    where(
      q,
      [c],
      exists(
        from o in Cdr,
          where:
            o.tenant_id == parent_as(:cdr).tenant_id and o.call_uuid == parent_as(:cdr).call_uuid and
              (o.disposition == "failed" or o.hangup_cause in ^@problem_causes or
                 (o.billsec > 2 and
                    fragment("(?->>'rtp_audio_in_media_packet_count') = '0'", o.facts)))
      )
    )
  end

  # Only digits, + and *: never LIKE wildcards from the user.
  defp digits(nil), do: ""
  defp digits(s), do: String.replace(s, ~r/[^0-9+*]/, "")

  defp date(s) when is_binary(s) and s != "" do
    case Date.from_iso8601(s) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp date(_), do: nil

  defp day_start(date, tz) do
    case DateTime.new(date, ~T[00:00:00], tz || "Etc/UTC") do
      {:ok, dt} -> DateTime.shift_zone!(dt, "Etc/UTC")
      {:gap, _, dt} -> DateTime.shift_zone!(dt, "Etc/UTC")
      {:ambiguous, dt, _} -> DateTime.shift_zone!(dt, "Etc/UTC")
      _ -> DateTime.new!(date, ~T[00:00:00], "Etc/UTC")
    end
  end
end
