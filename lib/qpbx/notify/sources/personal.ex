defmodule QPBX.Notify.Sources.Personal do
  @moduledoc """
  Personal alerts (for `QPBX.Notify.Sources.actions/1`): missed calls (`CallEvent`) and
  voicemail (`VoicemailReceived`), to the user of the extension; and emergency calls
  (`CallEvent` `emergency`, #59) to the company's admins.
  """
  use Gettext, backend: QPBX.Notify.Gettext
  alias QPBX.Core
  alias QPBX.Events.{CallEvent, VoicemailReceived}
  alias QPBX.Notify.AlertText

  @doc "The alerts a call or voicemail event calls for."
  def actions(%CallEvent{type: "missed", extension_ids: ids} = c) do
    for id <- ids,
        %Core.User{} = u <- [Core.extension_user(id)],
        do:
          {:raise,
           AlertText.put(
             %{
               kind: "missed_call",
               key: "missed:#{c.call_id}:#{id}",
               tenant_id: c.tenant_id,
               user_id: u.id,
               data: %{call_id: c.call_id, from: c.from}
             },
             {dgettext_noop("alerts", "Missed call from %{from}"), %{from: c.from}},
             {dgettext_noop("alerts", "%{caller} called and nobody answered."),
              %{caller: c.from_name || c.from}}
           )}
  end

  # The company's admins and chosen recipients (#59); the call's id keys it, one per call.
  def actions(%CallEvent{type: "emergency"} = c) do
    who = if c.from_name in [nil, "", c.from], do: c.from, else: "#{c.from} #{c.from_name}"
    l = c.location || %{}

    [
      {:raise,
       AlertText.put(
         %{
           kind: "emergency_call",
           key: "emergency:#{c.call_id}",
           tenant_id: c.tenant_id,
           data: %{
             call_id: c.call_id,
             number: c.to,
             extension_id: c.extension_id,
             caller: who,
             location: c.location,
             callback_number: c.callback_number,
             at: c.at
           }
         },
         {dgettext_noop("alerts", "Emergency call from %{caller}"), %{caller: who}},
         {dgettext_noop(
            "alerts",
            "%{caller} called the emergency number %{number} at %{time}. Location: %{location}. Call-back number: %{callback}."
          ),
          %{
            caller: who,
            number: c.to,
            time: local(c.at, c.tenant_id),
            location:
              Enum.join(Enum.reject([l[:name], l[:address]], &(&1 in [nil, ""])), ", ")
              |> blank("unknown"),
            callback: blank(c.callback_number, "none")
          }}
       )}
    ]
  end

  def actions(%VoicemailReceived{} = v) do
    case Core.extension_user(v.extension_id) do
      %Core.User{} = u ->
        [
          {:raise,
           AlertText.put(
             %{
               kind: "voicemail",
               key: "vm:#{v.voicemail_id}",
               tenant_id: v.tenant_id,
               user_id: u.id,
               data: %{voicemail_id: v.voicemail_id}
             },
             {dgettext_noop("alerts", "New voicemail from %{from}"), %{from: v.caller_number}},
             {dgettext_noop("alerts", "%{caller} left a %{seconds} second message."),
              %{caller: v.caller_name || v.caller_number, seconds: v.duration}}
           )}
        ]

      nil ->
        []
    end
  end

  def actions(_), do: []

  defp local(at, tid) do
    zone = (Core.get_tenant(tid) || %{timezone: "Etc/UTC"}).timezone

    case DateTime.shift_zone(at, zone) do
      {:ok, t} -> Calendar.strftime(t, "%Y-%m-%d %H:%M:%S %Z")
      _ -> Calendar.strftime(at, "%Y-%m-%d %H:%M:%S UTC")
    end
  end

  defp blank(v, default) when v in [nil, ""], do: default
  defp blank(v, _), do: v
end
