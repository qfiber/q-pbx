defmodule QPBX.Moves.Check do
  @moduledoc """
  What each cell tells the directory about a move before the switch: what stands in its way, the trunks to choose from, and what
  the admin has to do outside.
  """
  alias QPBX.Core
  alias QPBX.Moves.{Company, Move, Tables}

  import Company, only: [query!: 2, uuid: 1]

  # Names of phones: a list to read, and it goes along every time.
  @most 1_000

  @doc """
  In the old cell: `trunks` of the cell that the company uses, the `phones` set up by hand (their logins), and the `carriers`,
  its own trunks, that know this cell by its address.
  """
  @spec leaving(Move.t()) :: map()
  def leaving(%{organization_id: id}) do
    using =
      for(
        %{trunk: true, name: n} <- Tables.copied(),
        do: ~s(SELECT trunk_id FROM "#{n}" WHERE tenant_id = $1)
      )
      |> Enum.join(" UNION ")

    Company.in_company(id, fn ->
      %{
        trunks:
          named(
            "SELECT id::text, name FROM trunks WHERE tenant_id IS NULL AND id IN (#{using}) ORDER BY name",
            id
          ),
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
  end

  @doc "In the new cell: its `trunks`, and what `stands` in the way, as far as the rows that came tell."
  @spec coming(Move.t()) :: map()
  def coming(move) do
    trunks =
      for t <- Core.list_trunks(%Core.Scope{kind: :platform}),
          t.enabled,
          do: %{id: t.id, name: t.name}

    stands =
      for {code, true} <- [
            {"plan", lacks?(move, "plan_id", "plans")},
            {"reseller", lacks?(move, "reseller_id", "resellers")},
            {"emergency", not Core.emergency_route?(country(move))}
          ],
          do: code

    %{trunks: trunks, stands: stands}
  end

  # sobelow_skip ["SQL.Query"]
  defp lacks?(move, column, table) do
    [] !=
      query!(
        "SELECT 1 FROM move_rows r WHERE r.move_id = $1 AND r.table_name = 'tenants' AND r.row ->> '#{column}' IS NOT NULL AND NOT EXISTS (SELECT FROM #{table} t WHERE t.id::text = r.row ->> '#{column}')",
        [uuid(move.id)]
      )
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
