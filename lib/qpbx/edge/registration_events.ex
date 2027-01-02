defmodule QPBX.Edge.RegistrationEvents do
  @moduledoc """
  Kamailio reports a device login's registration changes (a new contact, a removal, an
  expiry) to the app; this turns each report into `QPBX.Events.ExtensionRegistration`. A
  device login is `<extension>` or `<extension>-<label>`, so its extension is the part before
  the first dash.
  """
  alias QPBX.Core
  alias QPBX.Events
  alias QPBX.Events.ExtensionRegistration

  @kinds %{
    # A renewal (the same contact again): no event, only call control is told (a call may be
    # waiting for a woken phone, QPBX.Telephony.PushWake).
    "refreshed" => {nil, nil},
    "registered" => {"registered", nil},
    "unregistered" => {"unregistered", "unregister"},
    "expired" => {"unregistered", "expired"}
  }

  @doc "Publishes the event for a report: `:ok`, or `{:error, :unknown}` (no such extension or bad report)."
  def report(%{"event" => event, "aor" => aor} = params)
      when is_map_key(@kinds, event) and is_binary(aor) do
    {type, reason} = @kinds[event]

    with [device, domain] <- String.split(aor, "@", parts: 2),
         [number | _] <- String.split(device, "-", parts: 2),
         %{} = ext <- Core.extension_at(String.downcase(domain), number) do
      # Where it is registered from now (nil once gone): its family picks FreeSWITCH's profile,
      # its transport whether calls to it offer SRTP. Before a waiting call dials it.
      contact = if type == "unregistered", do: nil, else: params["contact"]
      QPBX.Telephony.device_contact(device, domain, contact, params["proto"], params["edge"])

      if type in [nil, "registered"],
        do: QPBX.Telephony.registration_seen(ext.tenant_id, ext.extension_id, device)

      # The office network it registers from, if any, says where it is (#58).
      if type, do: Core.device_registered(ext.tenant_id, device, contact)

      if type, do: publish(type, reason, ext, device, params)
      :ok
    else
      _ -> {:error, :unknown}
    end
  end

  def report(_), do: {:error, :unknown}

  defp publish(type, reason, ext, device, params) do
    Events.publish(%ExtensionRegistration{
      type: type,
      reason: reason,
      tenant_id: ext.tenant_id,
      extension_id: ext.extension_id,
      extension: ext.number,
      device: device,
      contact: text(params["contact"]),
      user_agent: params |> Map.get("ua_hex") |> unhex() |> text(),
      at: DateTime.utc_now()
    })
  end

  # Kamailio sends the user agent hex-encoded, so nothing a phone sends there breaks the JSON.
  defp unhex(hex) when is_binary(hex) do
    case Base.decode16(hex, case: :mixed) do
      {:ok, text} -> if String.valid?(text), do: text
      :error -> nil
    end
  end

  defp unhex(_), do: nil

  defp text(v) when is_binary(v) and v != "", do: String.slice(v, 0, 200)
  defp text(_), do: nil
end
