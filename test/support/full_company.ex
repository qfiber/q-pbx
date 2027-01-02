defmodule QPBX.FullCompany do
  @moduledoc """
  A company with a row in every table that a move copies and a value in every column, whatever the
  tables are by now: made from the database's own catalog.
  """
  use Boundary, top_level?: true, check: [in: false, out: false]

  alias QPBX.Core.Vault
  alias QPBX.Fixtures
  alias QPBX.Moves.Tables
  alias QPBX.Repo
  alias QPBX.Storage

  # An owner of another kind: such a row is not a company's. And what the new cell looks at (`QPBX.Moves.Accept`).
  @fixed %{
    "passkeys" => %{
      "platform_admin_id" => nil,
      "reseller_admin_id" => nil,
      "public_key" => "\\x" <> Base.encode16(:erlang.term_to_binary(%{1 => 2, 3 => -7}))
    },
    "trunks" => %{
      "auth_mode" => "registration",
      "auth_username" => "login",
      "domain" => "carrier.example.test",
      "own_address" => "10.20.30.40",
      "codecs" => ["PCMA"],
      "fax_mode" => "t38",
      "caller_id_mode" => "own_number",
      "default_caller_id" => "+97231234567",
      "emergency_location" => "none"
    },
    "trunk_addresses" => %{
      "host" => "192.0.2.77",
      "port" => 5061,
      "transport" => "tls",
      "priority" => 1,
      "weight" => 1
    },
    "voice_agents" => %{
      "sip_user" => "agent",
      "host" => "agent.example.test",
      "port" => 5061,
      "transport" => "tls",
      "answer_seconds" => 15
    },
    "api_keys" => %{"reseller_id" => nil},
    "billing_discounts" => %{"reseller_id" => nil},
    "firewall_entries" => %{
      "level" => "tenant",
      "kind" => "allow",
      "scope" => "sip",
      "cidr" => "198.51.100.0/24",
      "family" => "v4"
    }
  }

  # Texts that the new cell takes only as what may be dialled (`QPBX.Core.ArrivalCheck`).
  @dialled ~w(number code external_caller_id forward_always forward_busy forward_no_answer follow_me_numbers callback_key
              callback_from add_prefix country_code national_prefix area_code international_prefixes outside_prefix)

  @doc "The company; `with:` columns set to a value (`{table, column} => value`), such as a trunk of the cell's own."
  def make(opts \\ []) do
    tenant = Fixtures.tenant_fixture()
    set = Keyword.get(opts, :with, %{})

    _ids =
      Enum.reduce(Tables.copied(), %{"tenants" => tenant.id}, fn table, ids ->
        Map.put(ids, table.name, fill(table, tenant, ids, set))
      end)

    tenant
  end

  defp fill(%{name: "tenants", files: files}, tenant, _ids, _set) do
    for column <- files,
        do: sql!("UPDATE tenants SET #{column} = $1 WHERE id = $2", [file(), uuid(tenant.id)])

    tenant.id
  end

  defp fill(table, tenant, ids, set) do
    id = Ecto.UUID.generate()

    links =
      for [column, _, target] <- columns(table.name),
          target,
          into: %{},
          do: {column, linked(target, ids)}

    set = for {{name, column}, v} <- set, name == table.name, into: %{}, do: {column, v}
    files = Map.new(table.files, &{&1, file()})
    secrets = Map.new(table.secrets, &{&1, hex(Vault.encrypt!("secret of #{table.name}.#{&1}"))})

    row =
      for([column, type, _] <- columns(table.name), into: %{}, do: {column, value(column, type)})
      |> Map.merge(links)
      |> Map.merge(files)
      |> Map.merge(secrets)
      |> Map.merge(Map.get(@fixed, table.name, %{}))
      |> Map.merge(set)
      |> Map.put("id", id)
      |> Map.put("tenant_id", tenant.id)
      |> Map.drop(table.numbered -- ["id"])

    sql!(~s(DELETE FROM "#{table.name}" WHERE tenant_id = $1), [uuid(tenant.id)])

    sql!(
      ~s{INSERT INTO "#{table.name}" OVERRIDING USER VALUE SELECT * FROM jsonb_populate_record(NULL::"#{table.name}", $1::text::jsonb)},
      [Jason.encode!(row)]
    )

    id
  end

  defp linked("destination_classes", _ids),
    do: "SELECT key FROM destination_classes LIMIT 1" |> sql!([]) |> List.first() |> List.first()

  defp linked(target, ids), do: ids[target]

  defp value(column, "_varchar") when column in @dialled,
    do: [value("number", "varchar"), value("number", "varchar")]

  defp value("format", "varchar"), do: "wav"
  defp value("username", "varchar"), do: "login-#{System.unique_integer([:positive])}"

  defp value(column, "varchar" = type) do
    if column in @dialled or String.ends_with?(column, "_number"),
      do: "+97#{System.unique_integer([:positive])}",
      else: value(type)
  end

  defp value(_column, type), do: value(type)

  defp value("uuid"), do: Ecto.UUID.generate()
  defp value("bool"), do: true
  defp value("bytea"), do: hex(:crypto.strong_rand_bytes(24))
  defp value("jsonb"), do: %{"a" => [1, 2.5, "שלום \"x\" \\ \n", nil], "b" => %{}}
  defp value("date"), do: "2026-12-31"
  defp value("time"), do: "23:59:58"
  defp value("timestamp"), do: "2026-12-31T23:59:58.123456"
  defp value("float8"), do: 32.085300000000004
  defp value("numeric"), do: 12.5
  defp value("int8"), do: 9_007_199_254_740_993
  defp value(int) when int in ~w(int2 int4), do: :rand.uniform(30_000)
  defp value("_" <> type), do: [value(type), value(type)]

  defp value(text) when text in ~w(varchar text citext),
    do: "é\\\"#{System.unique_integer([:positive])}"

  defp file do
    {:ok, key} = Storage.put("recordings", :crypto.strong_rand_bytes(40))
    key
  end

  defp columns(name) do
    sql!(
      """
      SELECT a.attname::text, t.typname::text,
        (SELECT c.confrelid::regclass::text FROM pg_constraint c WHERE c.contype = 'f' AND c.conrelid = a.attrelid AND c.conkey = ARRAY[a.attnum])
      FROM pg_attribute a JOIN pg_type t ON t.oid = a.atttypid
      WHERE a.attrelid = $1::text::regclass AND a.attnum > 0 AND NOT a.attisdropped
      """,
      [name]
    )
  end

  defp hex(bytes), do: "\\x" <> Base.encode16(bytes, case: :lower)
  defp uuid(id), do: Ecto.UUID.dump!(id)
  defp sql!(sql, args), do: Repo.query!(sql, args).rows
end
