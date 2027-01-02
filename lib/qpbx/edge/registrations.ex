defmodule QPBX.Edge.Registrations do
  @moduledoc """
  Keeps Kamailio's remote registrations (uac) equal to the enabled registration trunks. The
  password is decrypted only here and sent over the localhost JSON-RPC socket, never stored in
  a database view. Kamailio registers as the trunk id (`l_uuid`), so a carrier's INVITE to
  that user identifies the trunk, together with its source address (`refresh_sources/1`). Runs
  on every trunk change and every minute, which also restores the records after a Kamailio
  restart and follows the carriers' DNS.
  """
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Core.Trunk
  alias QPBX.Edge
  alias QPBX.Repo

  @expires 300
  @sources "edge_registrar_addresses"

  @doc "Adds, replaces and removes records until Kamailio matches the database."
  def sync do
    if Edge.config()[:jsonrpc_url], do: reconcile(), else: :ok
  end

  @doc """
  Stores the addresses each registration trunk's carrier may call from: every address of the
  trunk, host names resolved (IPv4 and IPv6). Kamailio reads them as permissions group
  1000 + edge id (`kamailio.address`). A name that does not resolve adds nothing (its calls are
  refused until it does). Returns `:changed` or `:same`.
  """
  @spec refresh_sources([struct()]) :: :changed | :same
  def refresh_sources(trunks \\ Core.registration_trunks()) do
    desired =
      MapSet.new(
        for t <- trunks,
            a <- t.addresses,
            ip <- resolve(a.host),
            do: %{edge_id: t.edge_id, ip: ip}
      )

    current = MapSet.new(Repo.all(from r in @sources, select: %{edge_id: r.edge_id, ip: r.ip}))

    if MapSet.equal?(desired, current) do
      :same
    else
      Repo.transaction(fn ->
        Repo.delete_all(@sources)

        Repo.insert_all(@sources, MapSet.to_list(desired))
      end)

      :changed
    end
  end

  defp resolve(host) do
    name = String.to_charlist(host)

    for fam <- [:inet, :inet6],
        {:ok, ips} <- [:inet.getaddrs(name, fam, 2_000)],
        ip <- ips,
        uniq: true,
        do: QPBX.Core.IP.to_string(ip)
  end

  defp sync_sources,
    do: if(refresh_sources() == :changed, do: Edge.reload_allowlist(), else: :ok)

  defp reconcile do
    with {:ok, dump} <- Edge.rpc("uac.reg_dump"), :ok <- sync_sources() do
      current = Map.new(List.wrap(dump), &{&1["l_uuid"], &1})
      desired = Map.new(Core.registration_trunks(), &{&1.id, record(&1)})
      adds = for {id, rec} <- desired, not same?(current[id], rec), do: add(rec)

      removes =
        for id <- Map.keys(current),
            not Map.has_key?(desired, id),
            do: Edge.rpc("uac.reg_remove", [id])

      case Enum.reject(adds ++ removes, &match?({:ok, _}, &1)) do
        [] -> :ok
        errors -> {:error, errors}
      end
    end
  end

  @doc "The uac record for a trunk; the first address (lowest priority) is the registrar."
  def record(%Trunk{} = t) do
    [first | _] = Enum.sort_by(t.addresses, & &1.priority)
    host = if String.contains?(first.host, ":"), do: "[#{first.host}]", else: first.host
    transport = if first.transport == "udp", do: "", else: ";transport=#{first.transport}"

    %{
      "l_uuid" => t.id,
      "l_username" => t.id,
      "l_domain" => Core.sip_base_domain(),
      "r_username" => t.username,
      "r_domain" => Trunk.domain(t),
      "auth_username" => t.auth_username || t.username,
      "auth_password" => t.password,
      "auth_proxy" => "sip:#{host}:#{first.port}#{transport}",
      "expires" => @expires
    }
    |> Map.merge(contact(t, first.transport))
  end

  # Where the carrier sends its calls, when not Kamailio's default (the service IPv4 address over
  # UDP): the service IPv6 address for an IPv6 registrar, TLS for one registered with over TLS, and
  # behind NAT the trunk's own address for us.
  defp contact(t, transport) do
    at = if transport == "tls", do: "5061;transport=tls", else: "5060"
    own = if Edge.behind_nat?(), do: t.own_address

    if Trunk.ipv6?(t),
      do: contact_v6(Edge.service_ipv6(), transport, at),
      else: contact_v4(own || if(transport == "tls", do: Edge.service_ipv4()), at)
  end

  defp contact_v6(nil, _transport, _at), do: %{}

  defp contact_v6(ip, transport, at) do
    [port | _] = String.split(at, ";")
    %{"socket" => "#{transport}:[#{ip}]:#{port}", "contact_addr" => "[#{ip}]:#{at}"}
  end

  defp contact_v4(nil, _at), do: %{}
  defp contact_v4(ip, at), do: %{"contact_addr" => "#{ip}:#{at}"}

  defp add(rec) do
    params = [
      rec["l_uuid"],
      rec["l_username"],
      rec["l_domain"],
      rec["r_username"],
      rec["r_domain"],
      ".",
      rec["auth_username"],
      rec["auth_password"],
      ".",
      rec["auth_proxy"],
      rec["expires"],
      0,
      0,
      rec["socket"] || ".",
      rec["contact_addr"] || "."
    ]

    Edge.rpc("uac.reg_add", params)
  end

  # Kamailio's dump has the same keys; a record differs if any of ours does.
  defp same?(nil, _rec), do: false

  defp same?(current, rec),
    do: Enum.all?(rec, fn {k, v} -> to_string(current[k]) == to_string(v) end)
end
