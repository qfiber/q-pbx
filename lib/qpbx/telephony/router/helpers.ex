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

  @doc """
  Text a tenant typed (a rule's name), made safe to hand FreeSWITCH as a variable's value:
  without `$`, `{`, `}`, `\\` and line breaks, nothing in it can expand (`${api(...)}` would run
  a FreeSWITCH command) or end the command.
  """
  def fs_text(text), do: String.replace(to_string(text), ~r/[${}\\\r\n]/, "")

  # FreeSWITCH's profile for a carrier: its media in the carrier's address family.
  def carrier_profile(trunk), do: if(Trunk.ipv6?(trunk), do: "qpbx6", else: "qpbx")

  # Caller ID for the legs to phones; the call's own a-leg variables are set by the call process.
  def globals(caller) do
    vars = %{
      "origination_caller_id_number" => caller.number,
      "origination_caller_id_name" => caller.name || caller.number
    }

    "{" <> encode(vars) <> "}"
  end

  def leg(vars, endpoint), do: "[" <> encode(vars) <> "]" <> endpoint

  # Values are ours (numbers, names, ids); names may hold commas or brackets, which would break
  # the dial string, so those are removed.
  defp encode(vars) do
    vars
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Enum.sort()
    |> Enum.map_join(",", fn {k, v} ->
      "#{k}=#{v |> to_string() |> String.replace(~r/[,\[\]{}'"\\]/, "")}"
    end)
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
