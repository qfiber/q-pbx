defmodule QPBX.Telephony.Call.EmergencyLocation do
  @moduledoc """
  An emergency call to a trunk set to send the location with the call (`emergency_location`
  `with_call`, #61): the caller's location (`QPBX.Core.login_location/2`) as a PIDF-LO part of
  the INVITE (`QPBX.Telephony.PidfLo`) and the `Geolocation` headers on the leg.

  The part goes in `sip_multipart` on the caller's channel, which FreeSWITCH copies to the
  carrier's leg; it is set or cleared before each trunk is tried, so a trunk set to `none` (or
  a caller with no known location) gets nothing, not even a multipart the phone sent.

  shortcut: the emergency calls FreeSWITCH places on its own while the app is down (#57) carry
  no location; add it there if an operator's carrier needs one even then.
  """
  alias QPBX.Telephony.ESL.Connection
  alias QPBX.Telephony.PidfLo
  alias QPBX.Telephony.Router.Helpers

  @doc "The dial `action` with the location's headers when it is sent; sets or clears the part."
  def put(action, %{emergency: true} = meta, s) do
    case action[:emergency_location] == "with_call" && where(s) do
      {%{} = l, source} ->
        uuid = s.call.uuid
        cid = "location-#{uuid}@qpbx"
        entity = entity(l.callback_number || (meta[:callback] && meta.callback.number), uuid)
        doc = PidfLo.document(l, source, entity, uuid, DateTime.utc_now())
        set(s, "set", "sip_multipart=" <> PidfLo.part(doc, cid))

        Enum.reduce(PidfLo.headers(cid), action, fn {k, v}, a ->
          %{a | dial: Helpers.put_global(a.dial, "#{k}=#{v}")}
        end)

      _ ->
        set(s, "unset", "sip_multipart")
        action
    end
  end

  def put(action, _meta, _s), do: action

  defp where(%{tenant_id: tid, call: %{auth_user: login}})
       when is_binary(tid) and is_binary(login),
       do: QPBX.Core.login_location(tid, login)

  defp where(_s), do: nil

  # The caller: the number to call back (as the call's event gives it), else the call itself.
  defp entity(nil, uuid), do: "urn:uuid:" <> uuid
  defp entity(number, _uuid), do: "tel:" <> number

  defp set(s, app, arg), do: Connection.execute(s.call.uuid, app, arg, Ecto.UUID.generate())
end
