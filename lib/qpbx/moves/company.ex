defmodule QPBX.Moves.Company do
  @moduledoc """
  A company's rows and files, read in the cell it leaves, for the cell it goes to. PostgreSQL turns a row into
  JSON, so every type survives as it is; a secret goes beside its row, opened, and the other cell encrypts it
  again with its own key. Rows are told apart by their content: each is in one of 4,096 buckets by its hash, and
  a bucket's digest says whether the other side has the same rows. So the same two questions bring a table over,
  go on after a cut, find what changed since, and prove that nothing is missing.
  """
  alias QPBX.Core.{Scope, Vault}
  alias QPBX.Moves.Tables
  alias QPBX.Repo
  alias QPBX.Storage

  @typedoc "A row as JSON text, and its secrets (Base64) by column. Never to be stored or logged."
  @type line :: %{required(String.t()) => String.t() | %{String.t() => String.t()}}
  @typedoc "By bucket: how many rows, their bytes, and their digest."
  @type buckets :: %{String.t() => [non_neg_integer() | String.t()]}

  # A large company's calls are read whole for their digests.
  @timeout 300_000

  @doc "The buckets of one table."
  @spec buckets(String.t(), Tables.table()) :: buckets()
  def buckets(tenant_id, table) do
    in_company(tenant_id, fn ->
      digests("SELECT #{row(table)}::text AS r FROM \"#{table.name}\" t WHERE #{goes(table)}", [
        uuid(tenant_id)
      ])
    end)
  end

  @doc "The buckets of the rows that `sql` gives as `r`, text of a jsonb: equal rows give equal text in every cell."
  # OFFSET 0: PostgreSQL would otherwise work out each row four times.
  # sobelow_skip ["SQL.Query"]
  @spec digests(String.t(), list()) :: buckets()
  def digests(sql, args) do
    """
    SELECT left(h, 3), count(*), sum(len), md5(string_agg(h, '' ORDER BY h COLLATE "C"))
    FROM (SELECT md5(r) AS h, octet_length(r) AS len FROM (#{sql} OFFSET 0) x OFFSET 0) y GROUP BY 1
    """
    |> query!(args)
    |> Map.new(fn [bucket, count, bytes, digest] -> {bucket, [count, bytes, digest]} end)
  end

  @doc "The rows of some of its buckets."
  @spec rows(String.t(), Tables.table(), [String.t()]) :: [line()]
  def rows(tenant_id, table, buckets) do
    columns = ["#{row(table)}::text" | for(s <- table.secrets, do: ~s(t."#{s}"))]

    sql =
      "SELECT #{Enum.join(columns, ", ")} FROM \"#{table.name}\" t " <>
        "WHERE #{goes(table)} AND left(md5(#{row(table)}::text), 3) = ANY($2)"

    in_company(tenant_id, fn ->
      for row <- query!(sql, [uuid(tenant_id), buckets]), do: line(table, row)
    end)
  end

  @doc """
  Some of its files by their keys, opened, until together they have `most` bytes (one at least): `{:ok, files, missing}`; missing:
  not the company's, gone, or unreadable here too. `{:error, key}`: the storage did not answer.
  """
  @spec files(String.t(), [String.t()], pos_integer()) ::
          {:ok, %{String.t() => binary()}, [String.t()]} | {:error, String.t()}
  def files(tenant_id, keys, most) do
    own = own_files(tenant_id, keys)
    {theirs, others} = Enum.split_with(keys, &(&1 in own))

    Enum.reduce_while(theirs, {:ok, %{}, others, 0}, fn
      _key, {:ok, _, _, bytes} = done when bytes >= most ->
        {:halt, done}

      key, {:ok, files, missing, bytes} ->
        case Storage.get(key) do
          {:ok, plain} ->
            {:cont, {:ok, Map.put(files, key, plain), missing, bytes + byte_size(plain)}}

          {:error, why} when why in [:enoent, :corrupt] ->
            {:cont, {:ok, files, [key | missing], bytes}}

          _ ->
            {:halt, {:error, key}}
        end
    end)
    |> then(fn done -> with {:ok, files, missing, _} <- done, do: {:ok, files, missing} end)
  end

  defp own_files(tenant_id, keys) do
    in_company(tenant_id, fn ->
      for table <- Tables.copied(),
          column <- table.files,
          sql =
            "SELECT \"#{column}\" FROM \"#{table.name}\" WHERE #{ours(table)} AND \"#{column}\" = ANY($2)",
          [key] <- query!(sql, [uuid(tenant_id), keys]),
          uniq: true,
          do: key
    end)
  end

  @doc """
  The tables and their columns, as one hash: the same in both cells or no row goes over, since a column that the other side
  does not know would be lost in silence.
  """
  @spec shape() :: String.t()
  def shape do
    names = Enum.map(Tables.copied(), & &1.name)

    [[hash]] =
      query!(
        """
        SELECT md5(string_agg(concat_ws(' ', table_name, column_name, udt_name), ',' ORDER BY table_name COLLATE "C", column_name COLLATE "C"))
        FROM information_schema.columns WHERE table_schema = 'public' AND table_name = ANY($1)
        """,
        [names]
      )

    # The list as well: a secret or file this release does not know as one. Not as maps: the order of their keys
    # changes with a restart.
    list = for t <- Tables.copied(), do: [t.name, t.secrets, t.files, t.trunk, t.numbered]

    :sha256
    |> :crypto.hash(hash <> inspect(list, limit: :infinity))
    |> Base.encode16(case: :lower)
  end

  @doc "In the new cell: its address and its own domain, if any; none before its rows came."
  @spec domains(QPBX.Moves.Move.t()) :: [String.t()]
  def domains(%{arrived_at: %DateTime{}, organization_id: id}) do
    case QPBX.Core.get_tenant(id) do
      nil -> []
      t -> Enum.reject([t.sip_domain, t.custom_domain], &is_nil/1)
    end
  end

  def domains(move) do
    "SELECT row ->> 'sip_domain', row ->> 'custom_domain' FROM move_rows WHERE move_id = $1 AND table_name = 'tenants'"
    |> query!([uuid(move.id)])
    |> List.flatten()
    # A certificate is asked for them before anything else of it is looked at.
    |> Enum.filter(&QPBX.Core.free_address?(&1, move.organization_id))
  end

  @doc "Runs `fun` under the company's row-level security, in one transaction."
  def in_company(tenant_id, fun),
    do: Scope.run(%Scope{kind: :tenant, tenant_id: tenant_id}, fun)

  # Names in the SQL come from `Tables` and the catalog, never from the other cell.
  defp row(table),
    do:
      "(" <>
        Enum.reduce(table.secrets ++ table.numbered, "to_jsonb(t)", &"#{&2} - '#{&1}'") <> ")"

  # Not what was sent about it to the platform's own recipients and webhooks, which stay.
  defp goes(%{name: "notifications"} = table),
    do:
      ours(table) <>
        " AND (alert_channel_id IS NULL OR EXISTS (SELECT FROM alert_channels c WHERE c.id = t.alert_channel_id AND c.tenant_id = $1))"

  defp goes(table), do: ours(table)

  @doc "The condition on a table's rows, the company being `$1`."
  def ours(%{name: "tenants"}), do: "id = $1"
  def ours(_), do: "tenant_id = $1"

  defp line(%{secrets: columns}, [row | secrets]) do
    opened =
      for {column, <<_, _::binary>> = secret} <- Enum.zip(columns, secrets),
          into: %{},
          do: {column, secret |> Vault.decrypt!() |> Base.encode64()}

    %{"row" => row, "secrets" => opened}
  end

  @doc false
  # sobelow_skip ["SQL.Query"]
  def query!(sql, args), do: Repo.query!(sql, args, timeout: @timeout, log: false).rows

  @doc false
  def uuid(id), do: Ecto.UUID.dump!(id)
end
