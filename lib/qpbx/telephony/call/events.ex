defmodule QPBX.Telephony.Call.Events do
  @moduledoc false
  # The call.* events of one call (QPBX.Events.CallEvent), from the call process's state.
  # Published synchronously, so their order is the call's order. A call no tenant claimed
  # publishes nothing.
  alias QPBX.Events
  alias QPBX.Events.CallEvent
  alias QPBX.Telephony.Call.Reach

  def started(s, action) do
    direction =
      cond do
        s.call.source == :trunk ->
          "inbound"

        reach = Reach.direction(s.call) ->
          reach

        is_map(action) and is_map(action[:trunk_call]) ->
          "outbound"

        # A dial rule's PIN first (#88), then out.
        is_map(action) and is_map(action[:then]) and is_map(action.then[:trunk_call]) ->
          "outbound"

        true ->
          "internal"
      end

    s = %{s | direction: direction}
    publish(s, "started", %{to: s.call.destination})
    s
  end

  @doc "The dial just started rings (once per dial); an extension rung is remembered for `missed`."
  def ringing(%{ringing: false, action: %{op: :dial} = a} = s) do
    publish(s, "ringing", %{target: target(a)})
    %{s | ringing: true}
  end

  def ringing(s), do: s

  @doc """
  A dial starts: its ringing is news again. When the caller is already answered (an IVR before
  it), FreeSWITCH sends no progress for the dial, so `ringing` goes out now.
  """
  def dialing(s) do
    s = new_dial(s)
    if Map.get(s, :up), do: ringing(s), else: s
  end

  defp new_dial(%{action: %{ext_id: id}} = s) when is_binary(id),
    do: %{s | ringing: false, rung: Enum.uniq(s.rung ++ [id])}

  defp new_dial(s), do: %{s | ringing: false}

  def answered(s) do
    publish(s, "answered", %{target: target(s.action)})
    s = Reach.connected(s, target(s.action))
    %{s | answered: true, answered_at: s.answered_at || DateTime.utc_now()}
  end

  @doc "An emergency call goes out (#59): where the phone is and the number to call back. Returns the location (or nil)."
  def emergency(s, meta) do
    {l, source} =
      if s.tenant_id && s.call.auth_user,
        do: QPBX.Core.login_location(s.tenant_id, s.call.auth_user),
        else: {nil, nil}

    shown = meta[:callback] && meta.callback.number

    publish(s, "emergency", %{
      to: meta.e164,
      location:
        l &&
          %{
            id: l.id,
            name: l.name,
            address: QPBX.Core.Location.one_line(l),
            latitude: l.latitude,
            longitude: l.longitude,
            source: Atom.to_string(source)
          },
      callback_number: (l && l.callback_number) || shown
    })

    l
  end

  def parked(s, slot) do
    publish(s, "parked", %{slot: slot})
    s
  end

  def retrieved(s, slot) do
    publish(s, "retrieved", %{slot: slot})
    s
  end

  def transferred(s, to) do
    publish(s, "transferred", %{to: to, target: target(s.action)})
    s
  end

  def ended(s, e) do
    disposition = disposition(s, e["Hangup-Cause"])

    publish(s, "ended", %{
      disposition: disposition,
      cause: e["Hangup-Cause"],
      duration: int(e["variable_duration"]),
      billsec: int(e["variable_billsec"])
    })

    if not s.answered and s.rung != [] and s.direction != "outbound",
      do: publish(s, "missed", %{extension_ids: s.rung, disposition: disposition})

    s
  end

  defp disposition(s, cause) do
    cond do
      s.answered or s.call.source == :reach -> "answered"
      s.vm -> "voicemail"
      cause in ["USER_BUSY", "CALL_REJECTED"] -> "busy"
      s.rung != [] or s.ringing -> "no_answer"
      true -> "failed"
    end
  end

  defp target(%{ext_id: id, ext_number: n}) when is_binary(id),
    do: %{type: "extension", extension_id: id, number: n}

  defp target(%{trunk_call: %{e164: n}}), do: %{type: "external", number: n}
  defp target(_), do: %{type: "other"}

  defp publish(%{tenant_id: nil}, _type, _fields), do: :ok

  defp publish(s, type, fields) do
    base = %CallEvent{
      type: type,
      tenant_id: s.tenant_id,
      call_id: s.call.uuid,
      direction: s.direction,
      from: Reach.from(s.call),
      from_name: s.call.caller_name,
      to: s.call.destination,
      extension_id: s.caller_ext && s.caller_ext.id,
      at: DateTime.utc_now()
    }

    Events.publish(struct!(base, fields))
  end

  defp int(nil), do: nil

  defp int(v) do
    case Integer.parse(v) do
      {n, _} -> n
      :error -> nil
    end
  end
end
