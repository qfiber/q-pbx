defmodule QPBX.Telephony.EmergencyNotice do
  @moduledoc """
  When one of a company's phones calls an emergency number, the extension or ring group the
  company chose (`QPBX.Core.set_emergency_notify/3`) rings, its screen showing "Emergency",
  the calling extension and where it is; whoever answers listens in on the call (#51's listen,
  `qpbx_listen`, so no `may_listen` is needed). The calling extension itself is not rung.
  Nobody chosen, or nobody to ring: nothing.

  shortcut: no spoken message yet; it needs recordings in every voice language (the screen says
  it meanwhile).
  """
  require Logger
  alias QPBX.Core
  alias QPBX.Telephony.{Cache, ClickToCall}
  alias QPBX.Telephony.Router.Extensions

  @doc "Rings the company's chosen phones to listen to extension `number`'s emergency call."
  def ring(tid, number, where) do
    with %{} = t <- Cache.tenant(tid),
         [_ | _] = ext_ids <- targets(t),
         {:ok, legs} <- legs(t, ext_ids, number) do
      display = sanitize(Enum.join(["Emergency", number, where] |> Enum.reject(&is_nil/1), " "))
      scope = %Core.Scope{kind: :tenant, tenant_id: tid}
      to = Core.feature_codes(scope)["listen"] <> number

      ClickToCall.ring_legs(scope, legs, to, {:system, "emergency"},
        origination_caller_id_number: number,
        # Quoted: the originate command splits at spaces.
        origination_caller_id_name: "'#{display}'",
        qpbx_listen: "emergency"
      )
    else
      _ -> :none
    end
  rescue
    e -> Logger.error("emergency notice for #{tid} not rung: #{Exception.message(e)}")
  end

  defp targets(%{tenant: %{emergency_notify_type: "extension", emergency_notify_id: id}}),
    do: [id]

  defp targets(%{tenant: %{emergency_notify_type: "ring_group", emergency_notify_id: id}} = t) do
    case Enum.find(t.ring_groups, &(&1.id == id)) do
      nil -> []
      g -> for %{type: "extension", extension_id: e} <- g.members, do: e
    end
  end

  defp targets(_), do: []

  # Every device of every extension but the caller's, each leg saying which login it is (who
  # listened, audited).
  defp legs(t, ext_ids, caller) do
    legs =
      for id <- Enum.uniq(ext_ids),
          %{} = ext <- [Cache.extension(t, :id, id)],
          ext.number != caller,
          d <- ext.devices,
          leg <- Extensions.device_legs(%{ext | devices: [d]}, t),
          do: "[qpbx_auth_user=#{d.sip_credential.username}," <> String.trim_leading(leg, "[")

    if legs == [], do: :none, else: {:ok, Enum.join(legs, ",")}
  end

  # A dial string's variables end at a comma or a quote.
  defp sanitize(text), do: text |> String.replace(~r/[,'"{}\[\]|^]/u, " ") |> String.slice(0, 60)
end
