defmodule QPBX.Moves.Late do
  @moduledoc """
  What the old cell recorded of a company after the last copy: emergency calls while it was paused, and calls that a phone or a carrier
  still brought there. The new cell asks once a minute, until the old one has removed its copy. Each record comes once, so one that is
  deleted here meanwhile stays deleted.
  """
  alias QPBX.Core
  alias QPBX.Moves.{Arrival, Company, Move, Prepare, Tables}
  alias QPBX.Repo

  import Company, only: [query!: 2, uuid: 1]

  # In the order they are written: when a row came, and its primary key.
  @tables [
    {"cdrs", "inserted_at", "id"},
    {"call_paths", "inserted_at", "call_uuid"},
    {"recordings", "inserted_at", "id"},
    # Of a call whose message was still being stored when it was paused.
    {"voicemails", "inserted_at", "id"},
    {"sip_messages", "at", "id"}
  ]

  # Its mailbox was deleted here.
  @no_mailbox "DELETE FROM move_rows r WHERE r.move_id = $1 AND r.table_name = $2 AND NOT EXISTS (SELECT FROM mailboxes m WHERE m.tenant_id = $3 AND m.id::text = r.row ->> 'mailbox_id') RETURNING 1"

  @doc """
  In the old cell: the records from `since` on (nil: from the pause), at most a day of them, up to ten minutes ago, since a
  recording is noted after its call. `until`: the next `since`.
  """
  @spec rows(String.t(), String.t() | nil) :: %{rows: map(), until: String.t() | nil}
  def rows(id, since) do
    span = """
    SELECT s::text, greatest(s, least(s + interval '1 day', now() AT TIME ZONE 'utc' - interval '10 minutes'))::text
    FROM (SELECT coalesce($2::text::timestamp, moving_at) AS s FROM tenants WHERE id = $1) x
    """

    case query!(span, [uuid(id), since]) do
      [["" <> from, until]] ->
        %{rows: Map.new(@tables, fn {name, at, _} -> {name, rows(id, name, at, from, until)} end)}
        |> Map.put(:until, until)

      # Removed.
      _ ->
        %{rows: %{}, until: since}
    end
  end

  # sobelow_skip ["SQL.Query"]
  defp rows(id, name, at, from, until) do
    sql =
      ~s|SELECT to_jsonb(t)::text FROM "#{name}" t WHERE tenant_id = $1 AND "#{at}" >= $2::text::timestamp AND "#{at}" < $3::text::timestamp|

    Company.in_company(id, fn ->
      for [row] <- query!(sql, [uuid(id), from, until]), do: %{"row" => row, "secrets" => %{}}
    end)
  end

  @doc "In the old cell: whether the new one has all records older than half an hour, so that its copy may go."
  # sobelow_skip ["SQL.Query"]
  @spec fetched?(Move.t()) :: boolean()
  def fetched?(%{organization_id: id, late_until: until}) do
    waiting =
      Enum.map_join(@tables, " OR ", fn {name, at, _} ->
        ~s|EXISTS (SELECT FROM "#{name}" x WHERE x.tenant_id = t.id AND x."#{at}" >= coalesce($2::timestamp, t.moving_at) AND x."#{at}" < now() AT TIME ZONE 'utc' - interval '30 minutes')|
      end)

    query!("SELECT #{waiting} FROM tenants t WHERE t.id = $1", [
      uuid(id),
      until && DateTime.to_naive(until)
    ]) != [[true]]
  end

  @doc "In the new cell: fetches and writes them, with their recordings."
  @spec fetch(Move.t()) :: :ok | {:error, String.t()}
  def fetch(move) do
    since = move.late_until && DateTime.to_iso8601(move.late_until)

    with {:ok, %{"rows" => %{} = rows, "until" => until}} <-
           Prepare.ask(move, "late", %{since: since}),
         {:ok, rows} <- wanted(move, rows),
         :ok <- keep(move, rows),
         :ok <- if(rows?(rows), do: Prepare.files(move), else: :ok) do
      write(move, until)
    else
      {:error, text} when is_binary(text) -> {:error, text}
      _ -> {:error, "unexpected answer"}
    end
  end

  # Deleted here since: nothing of it is taken, nor kept from a fetch before, and the old cell hears
  # that it may go there too.
  defp wanted(move, rows) do
    if Core.get_tenant(move.organization_id) do
      # Each comes again whole after a fetch that failed, perhaps changed.
      query!("DELETE FROM move_rows WHERE move_id = $1", [uuid(move.id)])
      {:ok, rows}
    else
      :ok = Arrival.forget_all(move)

      if Arrival.files_left?(move, :own) do
        {:error, "a file could not be removed from this cell"}
      else
        :ok = Arrival.clear(move)
        {:ok, %{}}
      end
    end
  end

  defp rows?(rows), do: Enum.any?(rows, fn {_, lines} -> lines != [] end)

  # Aside first, as the company was, but for those that came with the last copy.
  defp keep(move, rows) do
    Enum.reduce_while(@tables, :ok, fn {name, _, key}, :ok ->
      result = keep(move, name, key, rows[name] || [])
      {if(result == :ok, do: :cont, else: :halt), result}
    end)
  end

  # sobelow_skip ["SQL.Query"]
  defp keep(move, name, key, lines) do
    {:ok, table} = Tables.fetch(name)
    buckets = lines |> Enum.map(&bucket/1) |> Enum.uniq()

    known =
      ~s|DELETE FROM move_rows r USING "#{name}" t WHERE r.move_id = $1 AND r.table_name = $2 AND t.tenant_id = $3 AND t."#{key}"::text = r.row ->> '#{key}' RETURNING 1|

    with :ok <- Arrival.put(move, table, buckets, lines) do
      args = [uuid(move.id), name, uuid(move.organization_id)]

      Company.in_company(move.organization_id, fn ->
        query!(known, args)
        orphans(name, args)
      end)

      :ok
    end
  end

  defp orphans("voicemails", args), do: query!(@no_mailbox, args)
  defp orphans(_, _), do: :ok

  # As `Company` tells rows apart, not for security.
  # sobelow_skip ["Crypto.WeakHash"]
  defp bucket(%{"row" => row}),
    do: :md5 |> :crypto.hash(row) |> Base.encode16(case: :lower) |> binary_part(0, 3)

  defp write(move, until) do
    Repo.transaction(fn ->
      with :ok <- Arrival.write_some(move, Enum.map(@tables, &elem(&1, 0))),
           :ok <- Core.check_arrival_texts(move.organization_id) do
        noted(move, until)
      else
        {:error, {why, what}} -> Repo.rollback("late records: #{why}, #{what}")
        {:error, what} -> Repo.rollback("late records: not accepted, #{what}")
      end
    end)
    |> then(fn result -> with {:ok, :ok} <- result, do: :ok end)
  end

  defp noted(move, until) do
    :ok = Arrival.clear(move)

    query!(
      "UPDATE moves SET late_until = date_trunc('second', $2::text::timestamp), error = NULL WHERE id = $1 RETURNING 1",
      [uuid(move.id), until]
    )

    :ok
  end
end
