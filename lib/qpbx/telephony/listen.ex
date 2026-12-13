defmodule QPBX.Telephony.Listen do
  @moduledoc """
  Listen, whisper and barge-in (#51): a supervisor's call joins an extension's live call through
  FreeSWITCH's `eavesdrop` on that extension's own channel (the call it placed, or the leg that
  rings its phones). The supervisor hears both sides; `whisper` mixes their voice into what the
  extension hears only, `barge` into both sides. While listening, keys switch: 0 listen, 2
  whisper, 3 join, 1 speak to the other side only (FreeSWITCH's own), `*` stops.

  Who may: an extension marked `may_listen`, or a call the portal or API placed for a company
  admin (`qpbx_listen`, which no SIP request can set). Refused: the supervisor is told, and it is
  audited. A call on another media server is reached by a SIP leg to that server, whose dialplan
  runs the eavesdrop (`dialplan_apps/2`), as conference rooms do.
  """
  alias QPBX.Core
  alias QPBX.Telephony.{Answer, Calls, Router}
  alias QPBX.Telephony.Call.{Steps, Trail}
  alias QPBX.Telephony.ESL.Connection

  @modes ~w(listen whisper barge)

  @doc "The modes: `listen`, `whisper`, `barge`."
  def modes, do: @modes

  @doc "For the call process: the `%{op: :listen, mode, ext_id, number}` step (`Features`)."
  def run(%{op: :listen} = a, s) do
    by = s.caller_ext && s.caller_ext.number

    cond do
      not allowed?(s) ->
        audit("call.listen_refused", s, %{extension: a.number, mode: a.mode, by: by})
        Steps.run(refused(), s)

      found = find(s, a) ->
        {uuid, media, call_id} = found
        audit("call.listen", s, %{call_id: call_id, extension: a.number, mode: a.mode, by: by})
        send_to_call(call_id, {:listened, by || "portal", a.mode})

        for {app, arg} <- apps(uuid, media, s.call.media, a.mode),
            do: Connection.execute(s.call.uuid, app, arg, Ecto.UUID.generate(), lock: true)

        Trail.add(%{s | action: nil}, %{type: "listen", number: a.number, mode: a.mode})

      true ->
        Steps.run(Router.reject("NO_USER_RESPONSE"), s)
    end
  end

  # The emergency notice's listener may answer before the emergency service does: it waits for
  # the call, up to 20 s (its own call process only).
  defp find(s, a, tries \\ 20) do
    case target(s.tenant_id, a, s.call.uuid) do
      nil when tries > 1 ->
        if s.call[:listen_wait] do
          Process.sleep(1000)
          find(s, a, tries - 1)
        end

      found ->
        found
    end
  end

  defp allowed?(s),
    do: s.call[:listen] == true or (s.caller_ext && s.caller_ext[:may_listen]) == true

  defp refused,
    do: %{
      op: :reject,
      cause: "OUTGOING_CALL_BARRED",
      say: "ivr/ivr-not_have_permission.wav",
      note: "listening not allowed"
    }

  @doc """
  The channel to listen on for an extension (`a.ext_id`, `a.number`) in the tenant, among the
  answered calls other than `own`: `{channel, media server, call id}` or nil.
  """
  def target(tid, a, own) do
    Enum.find_value(Calls.summaries(), fn c ->
      cond do
        c.tenant_id != tid or c.call_id == own or not c.answered ->
          nil

        is_binary(a.ext_id) and c.extension_id == a.ext_id ->
          {c.call_id, c[:media], c.call_id}

        match?(%{uuid: _}, c[:peer]) and callee(c.peer.uuid) == a.number ->
          {c.peer.uuid, c[:media], c.call_id}

        true ->
          nil
      end
    end)
  end

  # The extension a phone's leg rings; asked only when someone listens, not on every bridge.
  defp callee(uuid) do
    case Connection.api(uuid, "uuid_getvar #{uuid} qpbx_callee") do
      {:ok, v} when is_binary(v) -> String.trim(v)
      _ -> nil
    end
  end

  @doc "The supervisor's applications: the eavesdrop here, or a leg to the server it is on."
  def apps(uuid, media, own_media, mode) when media == own_media or is_nil(media),
    do: dialplan_apps(uuid, mode)

  def apps(uuid, media, _own_media, mode),
    do: [
      {"bridge", "{sip_h_X-QPBX-Eavesdrop=#{uuid};#{mode}}sofia/qpbx/eavesdrop@#{media}:5080"},
      {"hangup", "NORMAL_CLEARING"}
    ]

  @doc "Answered, then the eavesdrop in `mode` on `uuid`; the call ends with it."
  def dialplan_apps(uuid, mode) when mode in @modes,
    do:
      Answer.apps() ++
        [{"set", "eavesdrop_enable_dtmf=true"}] ++
        Enum.map(vars(mode), &{"set", &1}) ++
        [{"eavesdrop", uuid}, {"hangup", "NORMAL_CLEARING"}]

  # Into the channel's write side: what its phone hears; its read side goes to the other party.
  defp vars("listen"), do: []
  defp vars("whisper"), do: ["eavesdrop_whisper_bleg=true"]
  defp vars("barge"), do: ["eavesdrop_whisper_aleg=true", "eavesdrop_whisper_bleg=true"]

  # The call listened to keeps it on its path.
  defp send_to_call(call_id, msg) do
    case GenServer.whereis(Calls.via(call_id)) do
      pid when is_pid(pid) -> send(pid, msg)
      nil -> :ok
    end
  end

  defp audit(action, s, details),
    do:
      Core.audit(
        {:system, "telephony"},
        action,
        %Core.Tenant{id: s.tenant_id},
        Map.put(details, :supervisor_call, s.call.uuid)
      )
end
