defmodule QPBX.Moves.Prepare do
  @moduledoc """
  In the new cell: fetches a company from the old one while it goes on working there, as much as is not here yet, and again
  from time to time. Cut off anywhere it goes on where it was, since every round begins with what both sides have. One process
  per move in the whole cell; `QPBX.Moves.Follow` starts it.
  """
  require Logger
  import Ecto.Query
  alias QPBX.{Core, Directory}
  alias QPBX.Moves.{Arrival, Company, Move, Tables}
  alias QPBX.Repo

  # A few seconds at the usual pace. Not less: for each answer the old cell reads the whole table
  # (300,000 calls: 3 seconds).
  @rows_bytes 32_000_000
  @files_at_once 50
  # Prepared so long ago, it is brought up to date.
  @again_minutes 15
  # The slowest pace allowed (`move_mbit_per_second`) brings 560 MB meanwhile.
  @opts [receive_timeout: 300_000, request_timeout: 900_000, max_body: 560_000_000]

  @doc "Starts it unless it runs, or was done a moment ago."
  @spec start(Move.t()) :: :ok
  def start(move) do
    if due?(move) do
      {:ok, _} = Task.Supervisor.start_child(QPBX.Moves.Tasks, fn -> alone(move) end)
    end

    :ok
  end

  defp due?(%{prepared_at: nil}), do: true
  defp due?(%{error: "" <> _}), do: true
  defp due?(m), do: DateTime.diff(DateTime.utc_now(), m.prepared_at, :minute) >= @again_minutes

  defp alone(move) do
    if :global.register_name({__MODULE__, move.id}, self()) == :yes, do: run(move)
  end

  @doc "One round: `:ok` when all that the old cell had is here. How it went is kept with the move."
  @spec run(Move.t()) :: :ok | {:error, String.t()}
  def run(move) do
    result = with(:ok <- not_here(move), :ok <- rows(move), do: files(move))
    kept(move, result)
  rescue
    # Never what it says: that may quote a row.
    e ->
      Logger.error("move #{move.id}: #{inspect(e.__struct__)}")
      kept(move, {:error, "unexpected answer, or this cell's database refused it"})
  end

  defp kept(move, :ok) do
    note(move, prepared_at: DateTime.utc_now(:second), error: nil)
    :ok
  end

  defp kept(move, {:error, text}) do
    note(move, error: Directory.line(text))
    {:error, text}
  end

  defp not_here(move) do
    if Core.get_tenant(move.organization_id),
      do: {:error, "this company is in this cell"},
      else: :ok
  end

  defp rows(move) do
    with {:ok, tables} <- compared(move) do
      total = tables |> Enum.map(fn {_, theirs, _} -> counted(theirs) end) |> Enum.sum()

      wanted =
        tables |> Enum.map(fn {_, theirs, w} -> counted(Map.take(theirs, w)) end) |> Enum.sum()

      note(move, rows_total: total, rows_done: total - wanted)
      each(tables, fn {table, theirs, wanted} -> table(move, table, theirs, wanted) end)
    end
  end

  # What each table lacks here; what is only here goes at once.
  defp compared(move) do
    Enum.reduce_while(Tables.copied(), {:ok, []}, fn table, {:ok, done} ->
      case ask(move, "buckets", %{table: table.name}) do
        {:ok, %{"buckets" => theirs}} when table.name == "tenants" and map_size(theirs) != 1 ->
          {:halt, {:error, "this company is not in the other cell"}}

        {:ok, %{"buckets" => %{} = theirs}} ->
          ours = Arrival.buckets(move, table)
          :ok = Arrival.put(move, table, Map.keys(ours) -- Map.keys(theirs), [])
          {:cont, {:ok, [{table, theirs, wanted(table, theirs, ours)} | done]}}

        error ->
          {:halt, unexpected(error)}
      end
    end)
  end

  # A secret is in no digest, so such a table (none is large) comes whole every time.
  defp wanted(%{secrets: [_ | _]}, theirs, _ours), do: Map.keys(theirs)
  defp wanted(_table, theirs, ours), do: for({b, d} <- theirs, ours[b] != d, do: b)

  defp counted(buckets), do: buckets |> Enum.map(fn {_, [count | _]} -> count end) |> Enum.sum()

  defp table(move, table, theirs, wanted) do
    bytes = fn bucket -> theirs |> Map.fetch!(bucket) |> Enum.at(1) end

    wanted
    |> Enum.chunk_while(
      {[], 0},
      fn bucket, {chunk, size} ->
        if chunk != [] and size + bytes.(bucket) > @rows_bytes,
          do: {:cont, chunk, {[bucket], bytes.(bucket)}},
          else: {:cont, {[bucket | chunk], size + bytes.(bucket)}}
      end,
      fn {chunk, _} -> {:cont, chunk, nil} end
    )
    |> Enum.reject(&(&1 == []))
    |> each(&fetch(move, table, &1))
  end

  defp fetch(move, table, buckets) do
    with {:ok, %{"rows" => lines}} when is_list(lines) <-
           ask(move, "rows", %{table: table.name, buckets: buckets}),
         :ok <- Arrival.put(move, table, buckets, lines) do
      Repo.update_all(from(m in Move, where: m.id == ^move.id), inc: [rows_done: length(lines)])
      :ok
    else
      error -> unexpected(error)
    end
  end

  defp files(move) do
    %{here: here, wanted: wanted, gone: gone} = Arrival.files(move)
    :ok = Arrival.forget(move, gone)
    note(move, files_total: length(here) + length(wanted), files_done: length(here))

    with :ok <- wanted |> Enum.chunk_every(@files_at_once) |> each(&fetch_files(move, &1)) do
      note(move, files_missing: Arrival.count_missing(move))
      :ok
    end
  end

  defp fetch_files(_move, []), do: :ok

  defp fetch_files(move, keys) do
    with :ok <- Arrival.expect(move, keys),
         {:ok, %{"files" => %{} = files, "missing" => missing}} when is_list(missing) <-
           ask(move, "files", %{keys: keys}),
         [_ | _] = got <- Enum.filter(keys, &(is_map_key(files, &1) or &1 in missing)),
         :ok <- each(got, &take_file(move, &1, files[&1])) do
      Repo.update_all(from(m in Move, where: m.id == ^move.id), inc: [files_done: length(got)])
      fetch_files(move, keys -- got)
    else
      error -> unexpected(error)
    end
  end

  defp take_file(move, key, nil),
    do: if(Arrival.missing(move, key), do: :ok, else: {:error, "the move was cancelled"})

  defp take_file(move, key, data), do: Arrival.put_file(move, key, Base.decode64!(data))

  defp each(list, fun) do
    Enum.reduce_while(list, :ok, fn item, :ok ->
      result = fun.(item)
      {if(result == :ok, do: :cont, else: :halt), result}
    end)
  end

  defp ask(move, question, body) do
    body = Map.merge(body, %{move: move.id, shape: Company.shape()})

    with {:error, {_, error}} <-
           Directory.ask_other_cell(move.peer_address, "/move/" <> question, body, @opts),
         do: {:error, refusal(error)}
  end

  defp refusal("other_release"), do: "the two cells are not on the same release"
  defp refusal("not_found"), do: "the other cell does not know of this move yet"
  defp refusal("storage"), do: "the other cell cannot read its files now"
  defp refusal(_), do: "the other cell cannot answer"

  defp unexpected({:error, text}) when is_binary(text), do: {:error, text}
  defp unexpected(_), do: {:error, "unexpected answer"}

  defp note(move, fields),
    do: Repo.update_all(from(m in Move, where: m.id == ^move.id), set: fields)
end
