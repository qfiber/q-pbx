defmodule QPBX.Telephony.Router.Helpers do
  @moduledoc false
  # What every part of the router shares: lookups in the tenant snapshot, the dial-string
  # pieces and the plain actions.
  alias QPBX.Core.Trunk

  def device_extension(t, auth_user) do
    Enum.find(t.extensions, fn e ->
      Enum.any?(e.devices, &(&1.sip_credential.username == auth_user))
    end)
  end

  def extension(t, number), do: Enum.find(t.extensions, &(&1.number == number))

  def ring_group(t, number),
    do: number && Enum.find(Map.get(t, :ring_groups, []), &(&1.number == number))

  def outside_caller_id(ext, t), do: ext.external_caller_id || first_did(t)

  def first_did(t) do
    case Enum.filter(t.dids, &is_nil(&1.alias_of_id)) |> Enum.sort_by(& &1.number) do
      [d | _] -> d.number
      [] -> nil
    end
  end

  # FreeSWITCH's profile for a carrier: its media in the carrier's address family.
  def carrier_profile(trunk), do: if(Trunk.ipv6?(trunk), do: "qpbx6", else: "qpbx")

  # The From (and Remote-Party-ID) host towards a carrier, instead of FreeSWITCH's loopback
  # address: a registration trunk's registrar (the domain it registers in), else the service
  # IPv4 address. None known (no service address set): FreeSWITCH's own.
  # shortcut: an IPv6 trunk keeps FreeSWITCH's own (FreeSWITCH needs the address in brackets,
  # which a dial string cannot carry); set it on the channel if an IPv6 carrier checks it.
  def carrier_from(trunk) do
    if Trunk.ipv6?(trunk), do: %{}, else: carrier_from_v4(trunk)
  end

  defp carrier_from_v4(%{auth_mode: "registration", addresses: [first | _]}),
    do: %{"sip_invite_domain" => first.host}

  defp carrier_from_v4(_trunk) do
    ips = Application.get_env(:qpbx, QPBX.Telephony.Service, [])[:ips] || []

    case Enum.find(ips, &(not String.contains?(&1, ":"))) do
      nil -> %{}
      ip -> %{"sip_invite_domain" => ip}
    end
  end

  # Caller ID for the legs to phones; the call's own a-leg variables are set by the call process.
  def globals(caller) do
    vars = %{
      "origination_caller_id_number" => caller.number,
      "origination_caller_id_name" => caller.name || caller.number
    }

    "{" <> encode(vars) <> "}"
  end

  def leg(vars, endpoint), do: "[" <> encode(vars) <> "]" <> endpoint

  defp encode(vars) do
    vars
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Enum.sort()
    |> Enum.map_join(",", fn {k, v} -> "#{k}=#{fs_text(v)}" end)
  end

  @doc """
  Text a tenant chose (names, rule names), made safe for a FreeSWITCH dial string or channel
  variable: no `$`, commas, brackets, braces (no `${...}` expansion), quotes, backslashes, control
  characters, and none of the separators FreeSWITCH splits dial strings on before parsing
  them (`|` and `:_:`).
  """
  def fs_text(value) do
    value |> to_string() |> String.replace(~r/[$,\[\]{}'"\\|\x00-\x1f\x7f]/u, "") |> drop_split()
  end

  # Removing one ":_:" can join its neighbours into another ("::_:_::" -> ":_::").
  defp drop_split(text) do
    case String.replace(text, ":_:", "") do
      ^text -> text
      shorter -> drop_split(shorter)
    end
  end

  def reject(cause), do: %{op: :reject, cause: cause}

  def voicemail(ext, reason, otherwise),
    do: %{
      op: :voicemail,
      ext_id: ext.id,
      ext_number: ext.number,
      reason: reason,
      otherwise: otherwise
    }
end
