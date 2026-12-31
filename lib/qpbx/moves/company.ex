defmodule QPBX.Moves.Company do
  @moduledoc """
  A company's rows out of one cell's database and into another's. PostgreSQL turns a row into JSON
  and back, so every type survives as it is; a secret goes beside its row, opened, and is encrypted
  again with the key of the cell that writes it. Both sides run under the company's row-level
  security. The same release on both: a column the other side does not know would be lost in silence.
  """
  alias QPBX.Core.{Scope, Vault}
  alias QPBX.Moves.Tables
  alias QPBX.Repo

  @typedoc "A row as JSON text, and its secrets (Base64) by column. Never to be stored or logged."
  @type line :: %{required(String.t()) => String.t() | %{String.t() => String.t()}}

  @page 500

  @doc "Calls `each` with every table's name and its rows, some hundred at a time, in the order they are to be written."
  @spec read(String.t(), (String.t(), [line()] -> any())) :: :ok
  def read(tenant_id, each) do
    in_company(tenant_id, fn -> Enum.each(Tables.copied(), &read_table(&1, tenant_id, each)) end)
  end

  # Names in the SQL here come from `Tables` and the catalog, never from the other cell.
  # sobelow_skip ["SQL.Stream"]
  defp read_table(table, tenant_id, each) do
    Repo
    |> Ecto.Adapters.SQL.stream(select(table), [uuid(tenant_id)], max_rows: @page)
    |> Stream.reject(&(&1.rows == []))
    |> Enum.each(fn %{rows: rows} -> each.(table.name, Enum.map(rows, &line(table, &1))) end)
  end

  @doc """
  Writes a company that is not here yet, all of it or nothing: `parts` as `read/2` gave them.
  `trunks`: for each of the old cell's own trunks the one here that takes its place.
  """
  @spec write(String.t(), Enumerable.t(), %{String.t() => String.t()}) ::
          :ok | {:error, {:unknown_table | :not_this_company | :no_trunk | :refused, String.t()}}
  def write(tenant_id, parts, trunks \\ %{}) do
    in_company(tenant_id, fn ->
      Enum.reduce_while(parts, :ok, fn part, :ok ->
        result = write_part(part, tenant_id, trunks)
        {if(result == :ok, do: :cont, else: :halt), result}
      end)
    end)
  end

  defp write_part({name, lines}, tenant_id, trunks) do
    with {:ok, table} <- fetch(name),
         known = known_trunks(table, tenant_id, trunks),
         {:ok, changes} <- changes(table, lines, known),
         do: insert(table, lines, changes, tenant_id)
  end

  @doc "The keys of a company's files, each once."
  @spec file_keys(String.t()) :: [String.t()]
  def file_keys(tenant_id) do
    in_company(tenant_id, fn ->
      for %{name: name, files: files} = table <- Tables.copied(),
          column <- files,
          [key] <-
            query!(~s(SELECT "#{column}" FROM "#{name}" WHERE #{ours(table)}), [uuid(tenant_id)]),
          is_binary(key),
          uniq: true,
          do: key
    end)
  end

  defp in_company(tenant_id, fun), do: Scope.run(%Scope{kind: :tenant, tenant_id: tenant_id}, fun)

  defp select(%{name: name, secrets: secrets} = table) do
    row = Enum.reduce(secrets ++ table.numbered, "to_jsonb(t)", &"#{&2} - '#{&1}'")
    # A number's alias after the number it leads to.
    order = if name == "dids", do: " ORDER BY t.alias_of_id NULLS FIRST", else: ""

    ~s[SELECT #{Enum.join(["(#{row})::text" | for(s <- secrets, do: ~s(t."#{s}"))], ", ")} FROM "#{name}" t WHERE #{ours(table)}#{order}]
  end

  defp ours(%{name: "tenants"}), do: "id = $1"
  defp ours(_), do: "tenant_id = $1"

  defp line(%{secrets: columns}, [row | secrets]) do
    opened =
      for {column, <<_, _::binary>> = secret} <- Enum.zip(columns, secrets),
          into: %{},
          do: {column, secret |> Vault.decrypt!() |> Base.encode64()}

    %{"row" => row, "secrets" => opened}
  end

  defp fetch(name) do
    with :error <- Tables.fetch(name), do: {:error, {:unknown_table, name}}
  end

  # What differs here from the rows that came: their secrets under this cell's key, and their trunks.
  defp changes(table, lines, known) do
    trunks = if table.trunk, do: Enum.map(lines, &Jason.decode!(&1["row"])["trunk_id"]), else: []

    case Enum.find(trunks, &(&1 && not is_map_key(known, &1))) do
      nil when table.trunk ->
        {:ok, Enum.zip_with(lines, trunks, &Map.put(sealed(table, &1), "trunk_id", known[&2]))}

      nil ->
        {:ok, Enum.map(lines, &sealed(table, &1))}

      id ->
        {:error, {:no_trunk, id}}
    end
  end

  defp sealed(table, %{"secrets" => secrets}),
    do: for({column, v} <- secrets, column in table.secrets, into: %{}, do: {column, seal(v)})

  # The company's own trunks came with it; the old cell's have others in their place.
  defp known_trunks(%{trunk: false}, _tenant_id, _trunks), do: %{}

  defp known_trunks(_table, tenant_id, trunks) do
    own = query!("SELECT id::text FROM trunks WHERE tenant_id = $1", [uuid(tenant_id)])
    for [id] <- own, into: trunks, do: {id, id}
  end

  defp seal(secret),
    do: "\\x" <> (secret |> Base.decode64!() |> Vault.encrypt!() |> Base.encode16())

  # sobelow_skip ["SQL.Query"]
  defp insert(%{name: name} = table, lines, changes, tenant_id) do
    columns = columns(table)

    sql = """
    INSERT INTO "#{name}" (#{Enum.map_join(columns, ", ", &~s("#{&1}"))})
    SELECT #{Enum.map_join(columns, ", ", &~s(r."#{&1}"))} FROM unnest($2::text[], $3::text[]) WITH ORDINALITY AS l(was, more, n),
    LATERAL jsonb_populate_record(NULL::"#{name}", l.was::jsonb || l.more::jsonb) r WHERE r.#{ours(table)} ORDER BY l.n
    """

    rows = Enum.map(lines, & &1["row"])

    case Repo.query(sql, [uuid(tenant_id), rows, Enum.map(changes, &Jason.encode!/1)], log: false) do
      {:ok, %{num_rows: n}} when n == length(lines) ->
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

  # sobelow_skip ["SQL.Query"]
  defp query!(sql, args), do: Repo.query!(sql, args).rows
  defp uuid(id), do: Ecto.UUID.dump!(id)
end
