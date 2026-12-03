defmodule QPBX.Notify.Sources.Personal do
  @moduledoc """
  Personal alerts (for `QPBX.Notify.Sources.actions/1`): missed calls (`CallEvent`) and
  voicemail (`VoicemailReceived`), to the user of the extension.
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
end
