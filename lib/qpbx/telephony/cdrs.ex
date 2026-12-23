defmodule QPBX.Telephony.Cdrs do
  @moduledoc """
  Call detail records. FreeSWITCH writes every leg as JSON into the spool (`mod_json_cdr`);
  `CdrImporter` turns batches of them into `cdrs` rows here and rolls a-legs up into
  `usage_daily`. The call process tags the a-leg (and, exported, its b-legs) with `qpbx_*`
  variables so a row shows the tenant, the direction and extension numbers rather than device
  logins; trunk legs carry their trunk. Searching them: `QPBX.Telephony.Cdrs.Search`.
  """
  import Ecto.Query, only: [from: 2]
  alias QPBX.Core.LocalDay
  alias QPBX.Repo
  alias QPBX.Telephony.Cdr
  alias QPBX.Telephony.Cdrs.Search
  alias QPBX.Telephony.FsValue

  @directions ~w(inbound outbound internal)
  def directions, do: @directions

  ## From FreeSWITCH

  @doc """
  The applications that tag a call's a-leg for its CDR when it starts (`export` reaches the
  b-legs too): tenant, shown caller and its name, dialed destination, direction (inbound from a
  carrier, else internal until a carrier is dialed).
  """
  def tags(call, tenant_id, caller) do
    direction = QPBX.Telephony.Call.Reach.direction(call) || direction(call.source)

    [
      tenant_id && {"export", "qpbx_tenant=#{tenant_id}"},
      caller && {"export", "qpbx_caller=#{clean(caller)}"},
      # The caller's name (the phonebook's, #50) on its channel, and kept for the record.
      call[:caller_name] && {"set_profile_var", "caller_id_name=#{name(call.caller_name)}"},
      call[:caller_name] && {"set", "qpbx_caller_name=#{name(call.caller_name)}"},
      {"set", "qpbx_destination=#{clean(call.destination)}"},
      {"export", "qpbx_direction=#{direction}"}
    ]
    |> Enum.filter(& &1)
  end

  # Values go into FreeSWITCH applications' arguments: nothing that could split them.
  defp clean(v), do: v |> to_string() |> String.replace(~r/[^\w+*#@.\-]/u, "")
  defp name(v), do: QPBX.Telephony.Router.Helpers.fs_text(v)

  defp direction(:trunk), do: "inbound"
  defp direction(_), do: "internal"

  @doc """
  The row for one spooled leg (decoded JSON), or `:skip` for legs that are not calls of their
  own (the echo test's loopback channels).
  """
  def from_json(%{"variables" => v}) do
    v = Map.new(v, fn {k, val} -> {k, FsValue.decode(val)} end)

    # Loopback channels (the echo test), a caller's leg into a conference room on another media
    # server (its call is on the first) and anything without its ids are not calls of their own.
    if String.starts_with?(v["channel_name"] || "", "loopback/") or is_nil(uuid(v["uuid"])) or
         v["qpbx_room_leg"] == "true",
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
    leg = leg(v)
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
      caller_name: pick(v, ~w(qpbx_caller_name caller_id_name origination_caller_id_name)),
      destination: pick(v, destination_keys(leg)),
      trunk_id: uuid(v["qpbx_trunk_id"] || if(leg == "a", do: v["sip_h_X-QPBX-Trunk"])),
      destination_class: v["qpbx_class"],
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
    |> Map.new(fn {k, val} -> {k, clip(val)} end)
  end

  # The columns take 255 characters; a caller chooses their name and SIP call id.
  defp clip(text) when is_binary(text), do: String.slice(text, 0, 255)
  defp clip(other), do: other

  # FreeSWITCH places a click-to-call call's first leg itself, so it is "outbound" there; it is the
  # extension's call once its phone answers (the call process tags the caller then).
  defp leg(%{"qpbx_source" => "device", "qpbx_caller" => _}), do: "a"
  # A call placed for a company starts with the outside leg, answered or not.
  defp leg(%{"qpbx_placed" => _}), do: "a"
  defp leg(%{"direction" => "outbound"}), do: "b"
  defp leg(_), do: "a"

  # A click-to-call call's own leg rang its extension first (`qpbx_callee`): not where it went.
  defp destination_keys("a"), do: ~w(qpbx_destination qpbx_callee destination_number dialed_user)
  defp destination_keys("b"), do: ~w(qpbx_callee qpbx_destination destination_number dialed_user)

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

  @doc """
  The companies' answered seconds on calls to carriers started from `from` up to `to`, per
  destination class: `%{tenant_id => %{class => seconds}}` (billing). Each carrier leg by itself: a
  ring group's phone answering costs nothing.
  """
  def outbound_seconds(tenant_ids, %DateTime{} = from, %DateTime{} = to) do
    Repo.all(
      from c in Cdr,
        where: c.tenant_id in ^tenant_ids and c.started_at >= ^from and c.started_at < ^to,
        where: not is_nil(c.destination_class) and c.billsec > 0,
        group_by: [c.tenant_id, c.destination_class],
        select: {c.tenant_id, c.destination_class, sum(c.billsec)}
    )
    |> Enum.group_by(&elem(&1, 0), fn {_, class, seconds} -> {class, seconds} end)
    |> Map.new(fn {id, classes} -> {id, Map.new(classes)} end)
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

  defp local_day(at, tz), do: at |> LocalDay.local(tz) |> DateTime.to_date()

  ## For tenant admins (QPBX.Telephony.Cdrs.Search)

  defdelegate search(scope, filters, timezone, opts \\ []), to: Search
  defdelegate stream(scope, filters, timezone, fun), to: Search
  defdelegate usage_daily(scope, days \\ 31), to: Search
  defdelegate usage_by_tenant(reseller_scope, day), to: Search
end
