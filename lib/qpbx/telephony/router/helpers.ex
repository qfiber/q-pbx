defmodule QPBX.Telephony.Router.Helpers do
  @moduledoc false
  # What every part of the router shares: lookups in the tenant snapshot, the dial-string
  # pieces and the plain actions.
  alias QPBX.Core.Trunk
  alias QPBX.Telephony.Cache

  def device_extension(t, auth_user), do: Cache.extension(t, :login, auth_user)
  def extension(t, number), do: Cache.extension(t, :number, number)

  def ring_group(t, number),
    do: number && Enum.find(Map.get(t, :ring_groups, []), &(&1.number == number))

  def conference(t, number),
    do: number && Enum.find(Map.get(t, :conferences, []), &(&1.number == number))

  def queue(t, number),
    do: number && Enum.find(Map.get(t, :queues, []), &(&1.number == number))

  def paging_group(t, number),
    do: number && Enum.find(Map.get(t, :paging_groups, []), &(&1.number == number))

  # What a short number dials in the tenant: an extension, ring group, conference room, queue or
  # paging group.
  def dialable(t, number),
    do:
      extension(t, number) || ring_group(t, number) || conference(t, number) || queue(t, number) ||
        paging_group(t, number)

  def outside_caller_id(ext, t), do: ext.external_caller_id || first_did(t)

  # Calls the tenant's routing places (a ring group, a number's destination, an IVR) follow
  # the dial rules for everyone, not those of the extension that dialled.
  def company(ctx), do: Map.drop(ctx, [:by, :asks_pin])

  # An outbound route's enabled trunks, in failover order.
  def route_trunks(route, platform),
    do: for(id <- route.trunk_ids, trunk = platform.trunks[id], trunk.enabled, do: trunk)

  def first_did(t) do
    case Enum.filter(t.dids, &is_nil(&1.alias_of_id)) |> Enum.sort_by(& &1.number) do
      [d | _] -> d.number
      [] -> nil
    end
  end

  # FreeSWITCH's profile for a carrier: its media in the carrier's address family.
  def carrier_profile(trunk), do: if(Trunk.ipv6?(trunk), do: "qpbx6", else: "qpbx")

  # A carrier's leg: the request line and To name the carrier (its first address, or a
  # registration trunk's registrar); FreeSWITCH sends it to Kamailio (`sip_route_uri`), which
  # picks the address and moves to the next on failure. An IPv6 carrier: FreeSWITCH cannot send
  # an IPv6 request line from its 127.0.0.1 socket, nor take an IPv6 `sip_invite_domain`, so it
  # dials Kamailio with the From and To given whole, and Kamailio writes the request line.
  def carrier_leg(vars, %{addresses: [first | _]} = trunk, number) do
    if Trunk.ipv6?(trunk) do
      {host, vars} = Map.pop(vars, "sip_invite_domain")

      vars
      |> Map.put("sip_invite_to_uri", "<sip:#{number}@#{host_port(first)}>")
      |> put_from_uri(host, vars["origination_caller_id_number"])
      |> leg("sofia/qpbx6/#{number}@#{edge_hostport()}")
    else
      leg(
        Map.put(vars, "sip_route_uri", edge_uri(nil)),
        "sofia/qpbx/#{number}@#{host_port(first)}"
      )
    end
  end

  def carrier_leg(vars, trunk, number),
    do: leg(vars, "sofia/#{carrier_profile(trunk)}/#{number}@#{edge_hostport()}")

  @doc """
  Kamailio as FreeSWITCH reaches it: the edge at `host` (where a phone is registered), or with
  nil this media server's default edge (this server's own, or a cell's first).
  """
  @spec edge_uri(String.t() | nil) :: String.t()
  def edge_uri(host), do: "sip:" <> edge_hostport(host)

  defp edge_hostport(host \\ nil),
    do:
      bracket(host || Application.get_env(:qpbx, QPBX.Telephony, [])[:edge] || "127.0.0.1") <>
        ":5060"

  defp put_from_uri(vars, host, cid) when is_binary(host) and is_binary(cid),
    do: Map.put_new(vars, "sip_invite_from_uri", "<sip:#{cid}@#{bracket(host)}>")

  defp put_from_uri(vars, _host, _cid), do: vars

  defp host_port(%{host: host, port: port}) when port in [nil, 5060], do: bracket(host)
  defp host_port(%{host: host, port: port}), do: "#{bracket(host)}:#{port}"

  @doc """
  The variables of a leg to a carrier, the same for every call that reaches one: the number
  shown (the trunk's own when it says so), as the name too, never an internal name or login;
  the trunk's codecs only; the trunk and tenant for the trace and the CDR; the number's
  destination `class` for billing (nil: an emergency call, free); the From host.
  """
  def carrier_vars(trunk, cid, tenant_id, callee, class) do
    shown = if trunk.caller_id_mode == "own_number", do: trunk.default_caller_id, else: cid

    %{
      "sip_h_X-QPBX-Trunk-Edge" => trunk.edge_id,
      # For the SIP trace (QPBX.Telephony.Trace.Collector); Kamailio removes it.
      "sip_h_X-QPBX-Tenant" => tenant_id,
      "origination_caller_id_number" => shown,
      "origination_caller_id_name" => shown,
      # The carrier's codecs only: otherwise FreeSWITCH offers the one the caller's phone
      # settled on (Opus from a softphone), and a G.711-only carrier answers 488.
      # FreeSWITCH's list form (^^:a:b): a comma would end the variable in the dial string.
      "absolute_codec_string" => "^^:" <> Enum.join(trunk.codecs, ":"),
      "rtp_secure_media" => if(trunk.srtp, do: "mandatory"),
      "qpbx_trunk_id" => trunk.id,
      "qpbx_class" => class,
      "qpbx_direction" => "outbound",
      "qpbx_callee" => callee
    }
    |> Map.merge(carrier_from(trunk))
    |> Map.merge(account_from(trunk, shown))
  end

  # A carrier that knows its customer by the From: the account there, the number shown beside it.
  defp account_from(
         %{auth_mode: "registration", from_account: true} = trunk,
         shown
       ) do
    host = bracket(Trunk.domain(trunk))
    # A number's "+" stays: a carrier may compare the text.
    account = URI.encode(trunk.username, &(URI.char_unreserved?(&1) or &1 == ?+))

    %{
      "sip_invite_from_uri" => "<sip:#{account}@#{host}>",
      "sip_h_P-Asserted-Identity" => if(shown, do: "<sip:#{shown}@#{host}>")
    }
  end

  defp account_from(_trunk, _shown), do: %{}

  # The From (and Remote-Party-ID) host towards a carrier, instead of FreeSWITCH's loopback
  # address: the domain a registration trunk registers in, else the service
  # address in the trunk's family. None known (no service address set): FreeSWITCH's own.
  # An IPv6 one goes bare: FreeSWITCH adds the brackets itself.
  def carrier_from(%{auth_mode: "registration"} = trunk),
    do: %{"sip_invite_domain" => Trunk.domain(trunk)}

  def carrier_from(trunk), do: trunk |> Trunk.ipv6?() |> own_host()

  # The service address of that family as the From host.
  def own_host(v6?) do
    ips = Application.get_env(:qpbx, QPBX.Telephony.Service, [])[:ips] || []

    case Enum.find(ips, &(String.contains?(&1, ":") == v6?)) do
      nil -> %{}
      ip -> %{"sip_invite_domain" => ip}
    end
  end

  # An IPv6 address in a SIP URI is written in brackets.
  defp bracket(host), do: if(String.contains?(host, ":"), do: "[#{host}]", else: host)

  # Caller ID for the legs to phones; the call's own a-leg variables are set by the call process.
  def globals(caller) do
    vars = %{
      "origination_caller_id_number" => caller.number,
      "origination_caller_id_name" => caller.name || caller.number
    }

    "{" <> encode(vars) <> "}"
  end

  def leg(vars, endpoint), do: "[" <> encode(vars) <> "]" <> endpoint

  @doc "Adds `var` (`name=value`) to a dial string's variables for all legs (its one `{...}`)."
  def put_global("{" <> rest, var), do: "{" <> var <> "," <> rest
  def put_global(dial, var), do: "{" <> var <> "}" <> dial

  defp encode(vars) do
    vars
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Enum.sort()
    |> Enum.map_join(",", fn {k, v} -> "#{k}=#{value(v)}" end)
  end

  # A SIP URI with an IPv6 host passes as it is (FreeSWITCH matches brackets to find the end of
  # `[...]`); anything else is made safe.
  defp value(v) do
    v = to_string(v)

    if Regex.match?(~r/\A<sip:[\w+*#.~%-]+@\[[0-9a-fA-F:.]+\](:\d+)?>\z/, v),
      do: v,
      else: fs_text(v)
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
