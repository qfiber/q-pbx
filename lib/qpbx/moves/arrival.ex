defmodule QPBX.Moves.Arrival do
  @moduledoc """
  What has come of a company in the cell it goes to: its rows, kept aside until it is here, their secrets already under this cell's
  key, and its files, in their place under the keys they had. `write/3` makes the company of the rows.
  """
  alias QPBX.Core
  alias QPBX.Core.Vault
  alias QPBX.Moves.{Accept, Company, Move, Tables}
  alias QPBX.Repo
  alias QPBX.Storage

  import Company, only: [query!: 2, uuid: 1]

  @doc "The buckets of one table that are here."
  @spec buckets(Move.t(), Tables.table()) :: Company.buckets()
  def buckets(move, table) do
    Company.digests(
      "SELECT row::text AS r FROM move_rows WHERE move_id = $1 AND table_name = $2",
      [uuid(move.id), table.name]
    )
  end

  @doc "These buckets of a table are now these rows: `{:error, text}` when they are not of those buckets or that company."
  # sobelow_skip ["SQL.Query"]
  @spec put(Move.t(), Tables.table(), [String.t()], [Company.line()]) ::
          :ok | {:error, String.t()}
  def put(move, table, buckets, lines) do
    rows = Enum.map(lines, & &1["row"])
    more = Enum.map(lines, &Jason.encode!(sealed(table, &1["secrets"])))
    column = if table.name == "tenants", do: "id", else: "tenant_id"
    args = [uuid(move.id), table.name, buckets, move.organization_id, rows, more]

    Repo.transaction(fn ->
      query!(
        "DELETE FROM move_rows WHERE move_id = $1 AND table_name = $2 AND bucket = ANY($3)",
        Enum.take(args, 3)
      )

      %{num_rows: n} =
        Repo.query!(
          """
          INSERT INTO move_rows (move_id, table_name, bucket, row, more)
          SELECT $1, $2, left(md5(l.r::text), 3), l.r, l.more::jsonb
          FROM (SELECT was::jsonb AS r, more FROM unnest($5::text[], $6::text[]) x(was, more)) l
          WHERE left(md5(l.r::text), 3) = ANY($3) AND l.r ->> '#{column}' = $4::text
          """,
          args,
          log: false
        )

      if n != length(lines), do: Repo.rollback("the other cell sent rows it was not asked for")
    end)
    |> then(fn result -> with {:ok, _} <- result, do: :ok end)
  end

  defp sealed(table, secrets) do
    for {column, secret} <- secrets, column in table.secrets, into: %{} do
      {column, "\\x" <> (secret |> Base.decode64!() |> Vault.encrypt!() |> Base.encode16())}
    end
  end

  @doc "The files that the rows name, by whether they are here (`{here, wanted}`), and those here that no row names any more."
  @spec files(Move.t()) :: %{here: [String.t()], wanted: [String.t()], gone: [String.t()]}
  def files(move) do
    named =
      for table <- Tables.copied(),
          column <- table.files,
          [key] <-
            query!(
              "SELECT DISTINCT row ->> $3 FROM move_rows WHERE move_id = $1 AND table_name = $2 AND row ->> $3 IS NOT NULL",
              [uuid(move.id), table.name, column]
            ),
          into: MapSet.new(),
          do: key

    known =
      Map.new(
        query!("SELECT key, state FROM move_files WHERE move_id = $1", [uuid(move.id)]),
        &List.to_tuple/1
      )

    {here, wanted} = Enum.split_with(named, &(known[&1] in ~w(here missing)))
    %{here: here, wanted: wanted, gone: for({key, _} <- known, key not in named, do: key)}
  end

  @doc """
  Notes that these files are coming, before any is written: only then may their keys be written, or removed again. A key that
  has a file here is another company's, whatever the other cell says: `{:error, text}`.
  """
  @spec expect(Move.t(), [String.t()]) :: :ok | {:error, String.t()}
  def expect(move, keys) do
    known =
      for [k] <-
            query!("SELECT key FROM move_files WHERE move_id = $1 AND key = ANY($2)", [
              uuid(move.id),
              keys
            ]),
          do: k

    new = keys -- known

    if Enum.all?(new, &(Storage.get(&1) == {:error, :enoent})) do
      query!("INSERT INTO move_files (move_id, key) SELECT $1, unnest($2::text[])", [
        uuid(move.id),
        new
      ])

      :ok
    else
      {:error,
       "the other cell names files that are here already, or this cell's storage does not answer"}
    end
  end

  @doc "Writes a file that was expected and reads it back."
  @spec put_file(Move.t(), String.t(), binary()) :: :ok | {:error, String.t()}
  def put_file(move, key, plain) do
    with {:ok, ^key} <- Storage.put_as(key, plain),
         {:ok, ^plain} <- Storage.get(key),
         true <- noted?(move, key, "here") do
      :ok
    else
      # Cancelled meanwhile: nobody would remove it any more.
      false -> with _ <- Storage.delete(key), do: {:error, "the move was cancelled"}
      _ -> {:error, "a file could not be stored in this cell"}
    end
  end

  @doc "Notes a file that is not readable in the other cell either."
  def missing(move, key), do: noted?(move, key, "missing")

  defp noted?(move, key, state) do
    [] !=
      query!(
        "UPDATE move_files f SET state = $3 FROM moves m WHERE m.id = f.move_id AND m.role = 'in' AND f.move_id = $1 AND f.key = $2 RETURNING f.key",
        [uuid(move.id), key, state]
      )
  end

  @spec count_missing(Move.t()) :: non_neg_integer()
  def count_missing(move) do
    [[n]] =
      query!("SELECT count(*) FROM move_files WHERE move_id = $1 AND state = 'missing'", [
        uuid(move.id)
      ])

    n
  end

  @doc "Removes files that came and are not wanted any more."
  @spec forget(Move.t(), [String.t()]) :: :ok
  def forget(move, keys) do
    for key <- keys, Storage.delete(key) == :ok do
      query!("DELETE FROM move_files WHERE move_id = $1 AND key = $2", [uuid(move.id), key])
    end

    :ok
  end

  @doc """
  Removes a move that is over (`gone`, so a file still on its way finds nobody: `put_file/3`) and all that came. While the
  storage keeps one of its files the move stays, for the next time: its key must not be forgotten. Files of a company that is here are its own.
  """
  @spec drop(Move.t()) :: :ok
  def drop(%{role: "gone"} = move) do
    :ok = if Core.get_tenant(move.organization_id), do: clear(move), else: forget_all(move)

    query!(
      "DELETE FROM moves m WHERE id = $1 AND NOT EXISTS (SELECT FROM move_files WHERE move_id = m.id) RETURNING id",
      [uuid(move.id)]
    )

    :ok
  end

  @doc "Removes all the files noted with the move."
  @spec forget_all(Move.t()) :: :ok
  def forget_all(move) do
    keys = query!("SELECT key FROM move_files WHERE move_id = $1", [uuid(move.id)])
    forget(move, List.flatten(keys))
  end

  @doc "In the old cell, before its rows go: the files that go after them, so that a restart in between leaves none."
  @spec note_removal(Move.t(), [String.t()]) :: :ok
  def note_removal(move, keys) do
    query!(
      "INSERT INTO move_files (move_id, key, state) SELECT $1, unnest($2::text[]), 'here' ON CONFLICT DO NOTHING",
      [uuid(move.id), keys]
    )

    :ok
  end

  @doc "Whether files noted with this move are still to go; or with another move of the company (`:others`)."
  @spec files_left?(Move.t(), :own | :others) :: boolean()
  def files_left?(move, :own),
    do: query!("SELECT 1 FROM move_files WHERE move_id = $1 LIMIT 1", [uuid(move.id)]) != []

  def files_left?(move, :others) do
    sql =
      "SELECT 1 FROM move_files f JOIN moves m ON m.id = f.move_id WHERE m.organization_id = $1 AND m.id <> $2 LIMIT 1"

    query!(sql, [uuid(move.organization_id), uuid(move.id)]) != []
  end

  @doc "It is here: its files are its own, and what was kept aside goes."
  @spec settle(Move.t()) :: :ok
  def settle(move) do
    :ok = clear(move)

    query!("UPDATE moves SET arrived_at = now() AT TIME ZONE 'utc', error = NULL WHERE id = $1", [
      uuid(move.id)
    ])

    :ok
  end

  @doc false
  def clear(move) do
    for table <- ~w(move_rows move_files),
        do: query!("DELETE FROM #{table} WHERE move_id = $1", [uuid(move.id)])

    :ok
  end

  @doc "Adds the rows of these tables to the company, which is here (`QPBX.Moves.Late`)."
  @spec write_some(Move.t(), [String.t()]) :: :ok | {:error, {atom(), String.t()}}
  def write_some(move, names) do
    Company.in_company(move.organization_id, fn ->
      Tables.copied() |> Enum.filter(&(&1.name in names)) |> insert_all(move, %{})
    end)
  end

  @doc """
  Makes the company of its rows, all of it or nothing, and only when they are its own (`Accept`). `trunks`: for each of the old cell's own trunks the one here that takes its place.
  """
  @spec write(Move.t(), %{String.t() => String.t()}) ::
          :ok | {:error, {:not_this_company | :no_trunk | :refused | :not_accepted, String.t()}}
  def write(move, trunks \\ %{}) do
    written = fn ->
      with :ok <- known_trunks(move, trunks), do: insert_all(Tables.copied(), move, trunks)
    end

    # Looked at outside the company's row-level security, which would hide what it must not touch.
    Repo.transaction(fn ->
      with :ok <- Company.in_company(move.organization_id, written),
           :ok <- Accept.check(move.organization_id) do
        :ok
      else
        {:error, why} -> Repo.rollback(why)
      end
    end)
    |> then(fn result -> with {:ok, :ok} <- result, do: :ok end)
  end

  defp insert_all(tables, move, trunks) do
    Enum.find_value(tables, :ok, fn table ->
      with :ok <- insert(table, move, trunks), do: nil
    end)
  end

  defp known_trunks(move, trunks) do
    named = for(%{trunk: true, name: name} <- Tables.copied(), do: name)

    """
    SELECT DISTINCT row ->> 'trunk_id' FROM move_rows WHERE move_id = $1 AND table_name = ANY($2) AND row ->> 'trunk_id' IS NOT NULL
    EXCEPT SELECT row ->> 'id' FROM move_rows WHERE move_id = $1 AND table_name = 'trunks'
    """
    |> query!([uuid(move.id), named])
    |> List.flatten()
    |> Enum.find(&(not is_map_key(trunks, &1)))
    |> then(&if &1, do: {:error, {:no_trunk, &1}}, else: :ok)
  end

  # sobelow_skip ["SQL.Query"]
  defp insert(%{name: name} = table, move, trunks) do
    columns = columns(table)
    trunks = if table.trunk, do: trunks, else: %{}
    # A number's alias after the number it leads to.
    order = if name == "dids", do: " ORDER BY r.alias_of_id NULLS FIRST", else: ""

    sql = """
    INSERT INTO "#{name}" (#{Enum.map_join(columns, ", ", &~s("#{&1}"))})
    SELECT #{Enum.map_join(columns, ", ", &~s(r."#{&1}"))} FROM move_rows l,
    LATERAL jsonb_populate_record(NULL::"#{name}", l.row || l.more ||
      CASE WHEN $4::jsonb ? (l.row ->> 'trunk_id') THEN jsonb_build_object('trunk_id', $4::jsonb ->> (l.row ->> 'trunk_id')) ELSE '{}' END) r
    WHERE l.move_id = $2 AND l.table_name = $3 AND r.#{Company.ours(table)}#{order}
    """

    [[there]] =
      query!("SELECT count(*) FROM move_rows WHERE move_id = $1 AND table_name = $2", [
        uuid(move.id),
        name
      ])

    case Repo.query(sql, [uuid(move.organization_id), uuid(move.id), name, trunks],
           log: false,
           timeout: 300_000
         ) do
      {:ok, %{num_rows: ^there}} ->
        :ok

      {:ok, _} ->
        {:error, {:not_this_company, name}}

      # The database's own words may quote the row.
      {:error, %Postgrex.Error{postgres: %{code: code}}} ->
        {:error, {:refused, "#{name}: #{code}"}}
    end
  end

  defp columns(%{name: name, numbered: numbered}) do
    sql =
      "SELECT column_name::text FROM information_schema.columns WHERE table_schema = 'public' AND table_name = $1"

    for [column] <- query!(sql, [name]), column not in numbered, do: column
  end
end
