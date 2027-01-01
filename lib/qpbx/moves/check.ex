defmodule QPBX.Moves.Check do
  @moduledoc """
  What each cell tells the directory about a move before the switch: what stands in its way, the trunks to choose from, and what
  the admin has to do outside.
  """
  alias QPBX.{Core, Edge}
  alias QPBX.Core.TenantCertificate
  alias QPBX.Moves.{Arrival, Company, Move, Tables}

  import Company, only: [query!: 2, uuid: 1]

  # Names of phones: a list to read, and it goes along every time.
  @most 1_000

  @doc """
  In the old cell: `trunks` of the cell that the company uses, the `phones` set up by hand (their logins), the `carriers`,
  its own trunks, that know this cell by its address, and how many phones are `online`.
  """
  @spec leaving(Move.t()) :: map()
  def leaving(%{organization_id: id}) do
    using =
      for(
        %{trunk: true, name: n} <- Tables.copied(),
        do: ~s(SELECT trunk_id FROM "#{n}" WHERE tenant_id = $1)
      )
      |> Enum.join(" UNION ")

    # Not in the company's scope, which hides the cell's own trunks.
    trunks =
      named(
        "SELECT id::text, name FROM trunks WHERE tenant_id IS NULL AND id IN (#{using}) ORDER BY name",
        id
      )

    Company.in_company(id, fn ->
      %{
        trunks: trunks,
        phones:
          texts(
            "SELECT c.username FROM devices d JOIN sip_credentials c ON c.id = d.sip_credential_id WHERE d.tenant_id = $1 AND d.prov_secret IS NULL ORDER BY 1 LIMIT #{@most}",
            id
          ),
        carriers:
          texts(
            "SELECT name FROM trunks WHERE tenant_id = $1 AND auth_mode = 'ip' ORDER BY 1",
            id
          )
      }
    end)
    |> Map.put(:online, id |> Core.get_tenant() |> online() |> length())
  end

  @doc "In the old cell, once it is gone: whether its copy is `removed`, else the `calls` that still came for it, and when the `last_call` did."
  @spec left(Move.t()) :: map()
  def left(%{organization_id: id} = move) do
    case Core.get_tenant(id) do
      nil ->
        %{removed: not Arrival.files_left?(move, :own)}

      _ ->
        [[calls, last]] =
          query!(
            "SELECT count(*), max(c.started_at)::text FROM cdrs c JOIN tenants t ON t.id = c.tenant_id WHERE t.id = $1 AND c.leg = 'a' AND c.direction = 'inbound' AND c.started_at >= t.moving_at",
            [uuid(id)]
          )

        %{removed: false, calls: calls, last_call: last}
    end
  end

  @doc "Whether the new cell must have all its records by now (`QPBX.Moves.Late`)."
  @spec quiet?(String.t()) :: boolean()
  def quiet?(id) do
    [[busy]] =
      query!(
        "SELECT EXISTS (SELECT FROM cdrs WHERE tenant_id = $1 AND inserted_at > now() AT TIME ZONE 'utc' - interval '30 minutes')",
        [uuid(id)]
      )

    not busy
  end

  @doc """
  In the new cell: its `trunks`, and what `stands` in the way, as far as the rows that came tell; the `certificate` of the company's
  address, unless none is needed; where its names lead (`dns`, not while a company is switched: a name server may take seconds to answer); and
  once it is here, how many of its phones are `online` and which are `away`.
  """
  @spec coming(Move.t(), boolean()) :: map()
  def coming(move, dns? \\ true) do
    domains = Company.domains(move)
    certificate = certificate(domains)

    trunks =
      for t <- Core.list_trunks(%Core.Scope{kind: :platform}),
          t.enabled,
          do: %{id: t.id, name: t.name}

    stands =
      for {code, true} <- [
            {"plan", lacks?(move, "plan_id", "plans")},
            {"reseller", lacks?(move, "reseller_id", "resellers")},
            {"emergency", not Core.emergency_route?(country(move))},
            {"trunk_address", Core.trunk_address_taken?(trunk_addresses(move))},
            {"certificate", certificate not in [nil, "issued"]}
          ],
          do: code

    %{trunks: trunks, stands: stands, certificate: certificate}
    |> then(&if dns?, do: Map.put(&1, :dns, dns(domains)), else: &1)
    |> then(&if move.arrived_at, do: Map.put(&1, :phones, phones(move.organization_id)), else: &1)
  end

  defp certificate([]), do: nil

  defp certificate([address | _]) do
    if TenantCertificate.issues?() do
      case TenantCertificate.state(address) do
        {state, why} -> "#{state}: #{why}"
        state -> to_string(state)
      end
    end
  end

  # Mail for faxes has a name of its own, which the one for the company does not cover.
  defp dns([]), do: []

  defp dns([address | _] = domains) do
    fax = QPBX.Fax.mail_domain(%{sip_domain: address})

    for name <- Enum.uniq(domains ++ List.wrap(fax)) do
      {here, addresses} = Edge.leads_here(name)
      %{name: name, here: here, addresses: addresses}
    end
  end

  defp phones(id) do
    tenant = Core.get_tenant(id)
    online = online(tenant)

    logins =
      Company.in_company(id, fn ->
        texts(
          "SELECT username FROM sip_credentials WHERE tenant_id = $1 AND enabled ORDER BY 1",
          id
        )
      end)

    %{online: length(online), away: Enum.take(logins -- online, @most)}
  end

  defp online(nil), do: []

  defp online(%{sip_domain: domain}),
    do: for({login, ^domain} <- Edge.registered_devices(), do: login)

  # sobelow_skip ["SQL.Query"]
  defp lacks?(move, column, table) do
    [] !=
      query!(
        "SELECT 1 FROM move_rows r WHERE r.move_id = $1 AND r.table_name = 'tenants' AND r.row ->> '#{column}' IS NOT NULL AND NOT EXISTS (SELECT FROM #{table} t WHERE t.id::text = r.row ->> '#{column}')",
        [uuid(move.id)]
      )
  end

  # Calls in are told apart by the carrier's address. None once it is here: the rows are its own.
  defp trunk_addresses(move) do
    """
    SELECT a.row ->> 'host' FROM move_rows a JOIN move_rows t
      ON t.move_id = a.move_id AND t.table_name = 'trunks' AND t.row ->> 'id' = a.row ->> 'trunk_id' AND t.row ->> 'auth_mode' = 'ip'
    WHERE a.move_id = $1 AND a.table_name = 'trunk_addresses' AND a.row ->> 'host' IS NOT NULL
    """
    |> query!([uuid(move.id)])
    |> List.flatten()
  end

  # Its number rule's; nil: the platform's, which is the same in every cell.
  defp country(move) do
    "SELECT row ->> 'country_code' FROM move_rows WHERE move_id = $1 AND table_name = 'number_rules'"
    |> query!([uuid(move.id)])
    |> List.flatten()
    |> List.first()
  end

  defp named(sql, id), do: for([i, name] <- query!(sql, [uuid(id)]), do: %{id: i, name: name})
  defp texts(sql, id), do: for([text] <- query!(sql, [uuid(id)]), do: text)
end
