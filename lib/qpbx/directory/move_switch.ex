defmodule QPBX.Directory.MoveSwitch do
  @moduledoc """
  The switch of a company that moves (`QPBX.Directory.Moves`), on the directory, in this order:

  1. an admin asks for it (`ask/3`), and when nothing stands in the way (`blocked/1`) a try begins: `moving`;
  2. the new cell brings it up to date: `ready_at`;
  3. the old one waits until no call of it goes on, pauses it, and says so: `held_at`;
  4. the new one fetches the last changes, writes it, and before it commits asks for the names (`over/3`). They change cells in the transaction
     that makes the move `moved`: **the point of no return**.

  Whatever goes wrong before, or takes too long, ends the try: `preparing` again with a `problem`, and the old cell resumes it. No timer:
  what is late is noticed when a cell next asks, and before a switch.
  """
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Directory.{Cells, Index, Move}
  alias QPBX.Repo

  @actor {:system, "directory"}

  @doc "The switch is asked for, now or at `begin_at`; the same again changes how. The move is locked by the caller."
  @spec ask(Move.t(), map(), term()) ::
          {:ok, Move.t()} | {:error, Ecto.Changeset.t() | {:blocked, [map()]} | :not_found}
  def ask(%{state: "preparing"} = move, attrs, actor) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    cs = Move.changeset(%{move | begin_at: nil}, Map.put_new(attrs, "begin_at", now()))

    with {:ok, asked} <- Ecto.Changeset.apply_action(cs, :update),
         [] <- blocked(asked) do
      audit(actor, "directory.move_asked", move, %{begin_at: asked.begin_at})

      {:ok,
       cs |> Ecto.Changeset.force_change(:begin_at, asked.begin_at) |> Repo.update!() |> advance()}
    else
      [_ | _] = blocked -> {:error, {:blocked, blocked}}
      {:error, cs} -> {:error, cs}
    end
  end

  def ask(_move, _attrs, _actor), do: {:error, :not_found}

  @doc """
  What stands in the way: `%{code: code, names: names}` with `not_prepared`, `trunks` (those of the old cell without one
  chosen in the new), or what the new cell says: `plan`, `reseller`, `emergency` (no route in its country), `trunk_address`
  (a carrier's address that an IP trunk there has), `certificate`.
  """
  @spec blocked(Move.t()) :: [%{code: String.t(), names: [String.t()]}]
  def blocked(move) do
    offered = for t <- move.said["trunks"] || [], do: t["id"]
    used = move.old_said["trunks"]
    open = for t <- used || [], move.trunks[t["id"]] not in offered, do: t["name"]

    not_yet = is_nil(move.said["prepared_at"]) or is_nil(used)
    codes = if(not_yet, do: ["not_prepared"], else: []) ++ (move.said["stands"] || [])
    trunks = if open == [], do: [], else: [%{code: "trunks", names: open}]
    Enum.map(codes, &%{code: &1, names: []}) ++ trunks
  end

  @doc "What is due happens: a try begins, or ends because it took too long. The move is locked by the caller."
  @spec advance(Move.t()) :: Move.t()
  def advance(%{state: "preparing", begin_at: %DateTime{} = at} = move) do
    cond do
      DateTime.after?(at, now()) ->
        move

      blocked(move) != [] ->
        back(
          move,
          "something stands in the way: " <> Enum.map_join(blocked(move), ", ", & &1.code)
        )

      true ->
        audit(@actor, "directory.move_began", move)

        change(move,
          state: "moving",
          try: move.try + 1,
          begin_at: nil,
          problem: nil,
          ready_at: nil,
          held_at: nil
        )
    end
  end

  def advance(%{state: "moving", held_at: %DateTime{} = at} = move),
    do: if(late?(at, move.pause_minutes), do: back(move, "the pause took too long"), else: move)

  def advance(%{state: "moving", ready_at: %DateTime{} = at} = move) do
    # A cell asks once a minute until it knows of the try; ending the calls takes a moment too.
    most = move.wait_minutes + if(move.end_calls, do: move.pause_minutes, else: 2)

    if late?(at, most),
      do: back(move, "it had calls all the time, or its cell did not answer"),
      else: move
  end

  def advance(move), do: move

  @doc "Whether the old cell is to end the calls now."
  @spec ends_calls?(Move.t()) :: boolean()
  def ends_calls?(%{end_calls: true, ready_at: %DateTime{} = at, wait_minutes: wait}),
    do: late?(at, wait)

  def ends_calls?(_), do: false

  @doc "A cell did its part of the present try. The move is locked by the caller."
  @spec did(Move.t(), :from | :to, term()) :: Move.t()
  def did(%{state: "moving", try: try, ready_at: nil} = move, :to, try),
    do: change(move, ready_at: now())

  def did(%{state: "moving", try: try, ready_at: %DateTime{}, held_at: nil} = move, :from, try),
    do: change(move, held_at: now())

  def did(move, _cell, _try), do: move

  @doc """
  The new cell is about to commit the company: the names are its own from here on. The same try again is `:ok` again.
  `names`: those of the company as it is written there (`QPBX.Core.tenant_name_digests/1`), all of them its own in the old cell.
  """
  @spec over(struct(), String.t(), integer(), [String.t()]) ::
          :ok | {:error, :refused | :busy | :unknown_cell}
  def over(cell, id, try, names \\ []) do
    # The cell first, as wherever both are locked.
    with_move(cell, id, try, fn
      %{state: "moved"} ->
        :ok

      %{state: "moving", held_at: %DateTime{}} = move ->
        case Index.hand_over(move.organization_id, move.from_cell_id, cell, names) do
          :ok ->
            audit(@actor, "directory.moved", move)
            change(move, state: "moved", moved_at: now())
            :ok

          {:error, why} ->
            back(move, "its names cannot go to the new cell: #{why}")
            {:error, :refused}
        end

      _ ->
        {:error, :refused}
    end)
  end

  @doc "The new cell cannot take it: the try ends, and the old one goes on."
  @spec give_up(struct(), String.t(), integer(), String.t()) ::
          :ok | {:error, :refused | :busy | :unknown_cell}
  def give_up(cell, id, try, problem) do
    with_move(cell, id, try, fn
      %{state: "moving"} = move -> with %Move{} <- back(move, problem), do: :ok
      _ -> {:error, :refused}
    end)
  end

  defp with_move(cell, id, try, fun) do
    Cells.alone(cell, fn cell ->
      with {:ok, id} <- Ecto.UUID.cast(id),
           %Move{} = move <-
             Repo.one(
               from m in Move,
                 where: m.id == ^id and m.to_cell_id == ^cell.id,
                 lock: "FOR UPDATE"
             ),
           %{try: ^try} = move <- advance(move) do
        fun.(move)
      else
        _ -> {:error, :refused}
      end
    end)
  end

  defp back(move, problem) do
    audit(@actor, "directory.move_not_switched", move, %{problem: problem})

    change(move, state: "preparing", begin_at: nil, ready_at: nil, held_at: nil, problem: problem)
  end

  defp change(move, fields), do: move |> Ecto.Changeset.change(fields) |> Repo.update!()

  @doc false
  def audit(actor, action, move, more \\ %{}) do
    move = Repo.preload(move, [:from_cell, :to_cell])

    details = %{
      organization: move.organization_id,
      from: move.from_cell.name,
      to: move.to_cell.name
    }

    {:ok, _} = Core.audit(actor, action, move.from_cell, Map.merge(details, more))
  end

  defp late?(at, minutes), do: DateTime.diff(now(), at) >= minutes * 60
  defp now, do: DateTime.utc_now(:second)
end
