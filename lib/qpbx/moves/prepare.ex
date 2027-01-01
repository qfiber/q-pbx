defmodule QPBX.Moves.Prepare do
  @moduledoc """
  In the new cell: fetches a company from the old one while it goes on working there, as much as is not here yet, and again
  from time to time, once more when it is to be switched, and a last time while it is paused there. Cut off anywhere it goes on where it was, since every round begins with what both sides have. One process
  per move in the whole cell; `QPBX.Moves.Follow` starts it.
  """
  require Logger
  import Ecto.Query
  alias QPBX.{Core, Directory}
  alias QPBX.Moves.{Arrival, Company, Late, Move, Switch, Tables}
  alias QPBX.Repo

  # A few seconds at the usual pace. Not less: for each answer the old cell reads the whole table
  # (300,000 calls: 3 seconds).
  @rows_bytes 32_000_000
  @files_at_once 50
  # Prepared so long ago, it is brought up to date.
  @again_minutes 15
  # The slowest pace allowed (`move_mbit_per_second`) brings 560 MB meanwhile.
  @opts [receive_timeout: 300_000, request_timeout: 900_000, max_body: 560_000_000]

  # Not less of the disk is free, in percent: a full one stops this cell's own companies.
  @free 10
  # Rounds while it is paused, until nothing differs.
  @last_rounds 3

  @doc "Starts what is due, unless it runs."
  @spec start(Move.t()) :: :ok
  def start(move) do
    if due?(move) do
      {:ok, _} = Task.Supervisor.start_child(QPBX.Moves.Tasks, fn -> alone(move) end)
    end

    :ok
  end

  defp due?(%{state: "moved"}), do: true
  defp due?(%{state: "moving"} = m), do: m.hold or m.ready_try != m.try
  defp due?(%{prepared_at: nil}), do: true
  defp due?(%{error: "" <> _}), do: true
  defp due?(m), do: DateTime.diff(DateTime.utc_now(), m.prepared_at, :minute) >= @again_minutes

  defp alone(move) do
    # What it knew when it was started may be over: the one before it has just ended.
    if :global.register_name({__MODULE__, move.id}, self()) == :yes,
      do: with(%Move{role: "in"} = move <- Repo.reload(move), do: step(move))
  end

  @doc false
  def step(%{arrived_at: %DateTime{}} = move), do: careful(move, &Late.fetch/1)
  def step(%{state: "moved"} = move), do: careful(move, &Switch.arrive/1)
  def step(%{state: "moving", hold: true} = move), do: careful(move, &Switch.enter/1)

  def step(%{state: "moving"} = move),
    do: with(:ok <- run(move), do: note(move, ready_try: move.try))

  def step(move), do: run(move)

  @doc "Rounds until a comparison finds both cells the same: while it is paused in the old one."
  @spec catch_up(Move.t()) :: :ok | {:error, String.t()}
  def catch_up(move, left \\ @last_rounds)
  def catch_up(_move, 0), do: {:error, "it goes on changing in the old cell"}

  def catch_up(move, left) do
    with :ok <- run(move), {:ok, tables} <- compared(move) do
      same? = Enum.all?(tables, fn {_, theirs, _, ours} -> theirs == ours end)
      if same?, do: :ok, else: catch_up(move, left - 1)
    end
  end

  @doc "One round: `:ok` when all that the old cell had is here. How it went is kept with the move."
  @spec run(Move.t()) :: :ok | {:error, String.t()}
  def run(move) do
    careful(move, fn move ->
      with :ok <- not_here(move), :ok <- rows(move), :ok <- files(move) do
        note(move, prepared_at: DateTime.utc_now(:second), error: nil)
      end
    end)
  end

  defp careful(move, fun) do
    kept(move, fun.(move))
  rescue
    # Never what it says: that may quote a row.
    e ->
      Logger.error("move #{move.id}: #{inspect(e.__struct__)}")
      kept(move, {:error, "unexpected answer, or this cell's database refused it"})
  end

  defp kept(_move, :ok), do: :ok

  defp kept(move, {:error, text}) do
    note(move, error: Directory.line(text))
    {:error, text}
  end

  defp not_here(move) do
    cond do
      Core.get_tenant(move.organization_id) -> {:error, "this company is in this cell"}
      # The same files: they would be removed again.
      Arrival.files_left?(move, :others) -> {:error, "its old copy here is still being removed"}
      true -> :ok
    end
  end

  defp rows(move) do
    with {:ok, tables} <- compared(move) do
      total = tables |> Enum.map(fn {_, theirs, _, _} -> counted(theirs) end) |> Enum.sum()

      wanted =
        tables |> Enum.map(fn {_, theirs, w, _} -> counted(Map.take(theirs, w)) end) |> Enum.sum()

      note(move, rows_total: total, rows_done: total - wanted)
      each(tables, fn {table, theirs, wanted, _} -> table(move, table, theirs, wanted) end)
    end
  end

  # What each table lacks here; what is only here goes at once.
  defp compared(move) do
    case ask(move, "buckets", %{}) do
      {:ok, %{"buckets" => %{"tenants" => none}}} when none == %{} ->
        {:error, "this company is not in the other cell"}

      {:ok, %{"buckets" => %{"tenants" => %{}} = all}} ->
        {:ok,
         for table <- Tables.copied() do
           theirs = Map.fetch!(all, table.name)
           ours = Arrival.buckets(move, table)
           :ok = Arrival.put(move, table, Map.keys(ours) -- Map.keys(theirs), [])
           {table, theirs, wanted(table, theirs, ours), ours}
         end}

      error ->
        unexpected(error)
    end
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

  @doc false
  def files(move) do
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
    with :ok <- room(),
         :ok <- Arrival.expect(move, keys),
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

  defp room do
    case QPBX.Storage.free_percent() do
      {:ok, free} when free < @free -> {:error, "this cell's disk is too full: #{free}% free"}
      _ -> :ok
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

  @doc false
  def ask(move, question, body) do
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

  defp note(move, fields) do
    Repo.update_all(from(m in Move, where: m.id == ^move.id), set: fields)
    :ok
  end
end
