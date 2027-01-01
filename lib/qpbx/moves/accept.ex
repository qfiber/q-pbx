defmodule QPBX.Moves.Accept do
  @moduledoc """
  In the new cell: what came must be this company's own and as the forms here would take it, whatever the other cell sent. Looked at once the
  rows are written, in their transaction, before the switch is asked for.
  """
  alias QPBX.{Core, Firewall}
  alias QPBX.Moves.{Company, Tables}

  import Company, only: [query!: 2, uuid: 1]

  # Beside the company's own plan and reseller, which stand in the way when they are not here (`Check`).
  @platforms [{"outbound_routes", "destination_class"}, {"dids", "reseller_id"}]
  # A key that `wax_` decoded takes a few hundred bytes.
  @key_bytes 2_048

  @spec check(String.t()) :: :ok | {:error, {:not_accepted, String.t()}}
  def check(id) do
    with :ok <- links(id),
         :ok <- reseller(id),
         :ok <- passkeys(id),
         :ok <-
           if(Firewall.tenant_entries_valid?(id), do: :ok, else: refused("firewall_entries")),
         {:error, what} <- Core.check_arrival(id),
         do: refused(what)
  end

  defp refused(what), do: {:error, {:not_accepted, what}}

  # A foreign key only asks that the row exists, be it another company's or the platform's.
  # sobelow_skip ["SQL.Query"]
  defp links(id) do
    trunk = for %{trunk: true, name: n} <- Tables.copied(), do: {n, "trunk_id"}
    copied = for %{name: n} <- Tables.copied(), n != "tenants", do: n

    """
    SELECT c.conrelid::regclass::text, a.attname::text, c.confrelid::regclass::text, f.attname::text,
      EXISTS (SELECT FROM pg_attribute x WHERE x.attrelid = c.confrelid AND x.attname = 'tenant_id' AND NOT x.attisdropped)
    FROM pg_constraint c
    JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
    JOIN pg_attribute f ON f.attrelid = c.confrelid AND f.attnum = c.confkey[1]
    WHERE c.contype = 'f' AND c.conrelid::regclass::text = ANY($1) AND c.confrelid <> 'tenants'::regclass
    """
    |> query!([copied])
    |> Enum.reject(fn [table, column | _] -> {table, column} in (trunk ++ @platforms) end)
    |> Enum.find_value(:ok, fn [table, column, to, key, companys?] ->
      own =
        if companys?,
          do:
            ~s| AND NOT EXISTS (SELECT FROM "#{to}" o WHERE o."#{key}" = t."#{column}" AND o.tenant_id = $1)|,
          else: ""

      sql =
        ~s|SELECT 1 FROM "#{table}" t WHERE tenant_id = $1 AND "#{column}" IS NOT NULL#{own} LIMIT 1|

      if query!(sql, [uuid(id)]) != [], do: refused("#{table}.#{column}")
    end)
  end

  defp reseller(id) do
    sql =
      "SELECT 1 FROM dids d JOIN tenants t ON t.id = d.tenant_id WHERE t.id = $1 AND d.reseller_id IS NOT NULL AND d.reseller_id IS DISTINCT FROM t.reseller_id LIMIT 1"

    if query!(sql, [uuid(id)]) == [], do: :ok, else: refused("dids.reseller_id")
  end

  # Read back as an Erlang term at every sign-in: a compressed one (131, 80) may unpack to gigabytes.
  defp passkeys(id) do
    sql =
      "SELECT 1 FROM passkeys WHERE tenant_id = $1 AND (octet_length(public_key) > $2 OR substring(public_key FROM 2 FOR 1) = '\\x50') LIMIT 1"

    if query!(sql, [uuid(id), @key_bytes]) == [], do: :ok, else: refused("passkeys.public_key")
  end
end
