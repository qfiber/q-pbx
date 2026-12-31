defmodule QPBX.Directory.Moves do
  @moduledoc """
  On the directory: which company goes from which cell to which (`docs/MOVES.md`). Both cells ask for theirs every minute
  (`QPBX.Moves.Follow`); the old one lets the other read this company, known by its certificate and the move's id, for as
  long as it is on that list. The data goes from cell to cell, never through here.
  """
  import Ecto.Query
  alias QPBX.Directory.{Cell, Cells, Entry, Move, MoveSwitch}
  alias QPBX.Repo

  @counts ~w(rows_total rows_done files_total files_done files_missing)
  @highest 1_000_000_000_000
  # What the new cell may say stands in the way; how many names a cell gives in one list.
  @stands ~w(plan reseller emergency)
  @most 1_000

  @spec start(String.t(), String.t(), term()) ::
          {:ok, Move.t()} | {:error, :not_found | :same_cell | :busy}
  def start(organization_id, to_name, actor) do
    Repo.transaction(fn ->
      # Locked by id: two moves between the same cells, started at once, one after the other.
      cells = Repo.all(from c in joined(), order_by: c.id, lock: "FOR UPDATE")
      to = Enum.find(cells, &(&1.name == to_name))

      with {:ok, id} <- Ecto.UUID.cast(organization_id),
           [from_id] <-
             Repo.all(
               from e in Entry,
                 where: e.organization_id == ^id and e.kind == "slug",
                 select: e.cell_id
             ),
           %Cell{} = from <- Enum.find(cells, &(&1.id == from_id)),
           {:to, %Cell{}} <- {:to, to},
           {:same, false} <- {:same, from.id == to.id},
           {:busy, false} <- {:busy, busy?(id, [from.id, to.id])} do
        move = Repo.insert!(%Move{organization_id: id, from_cell: from, to_cell: to})
        MoveSwitch.audit(actor, "directory.move_started", move)
        move
      else
        {:same, true} -> Repo.rollback(:same_cell)
        {:busy, true} -> Repo.rollback(:busy)
        _ -> Repo.rollback(:not_found)
      end
    end)
  end

  # One company at a time between two cells.
  defp busy?(id, pair) do
    Repo.exists?(
      from m in open(),
        where: m.organization_id == ^id or (m.from_cell_id in ^pair and m.to_cell_id in ^pair)
    )
  end

  @spec cancel(String.t(), term()) :: {:ok, Move.t()} | {:error, :not_found}
  def cancel(id, actor) do
    Repo.transaction(fn ->
      with {:ok, id} <- Ecto.UUID.cast(id),
           {1, [move]} <-
             Repo.update_all(from(m in open(), where: m.id == ^id, select: m), set: ended()) do
        move = Repo.preload(move, [:from_cell, :to_cell])
        MoveSwitch.audit(actor, "directory.move_cancelled", move)
        move
      else
        _ -> Repo.rollback(:not_found)
      end
    end)
  end

  @spec switch(String.t(), map(), term()) ::
          {:ok, Move.t()} | {:error, Ecto.Changeset.t() | {:blocked, [map()]} | :not_found}
  def switch(id, attrs, actor) do
    Repo.transaction(fn ->
      with {:ok, id} <- Ecto.UUID.cast(id),
           %Move{} = move <- Repo.one(from m in Move, where: m.id == ^id, lock: "FOR UPDATE"),
           {:ok, move} <- MoveSwitch.ask(move, attrs, actor) do
        Repo.preload(move, [:from_cell, :to_cell])
      else
        {:error, reason} -> Repo.rollback(reason)
        _ -> Repo.rollback(:not_found)
      end
    end)
  end

  @doc "A cell is removed: its moves end."
  @spec cell_gone(String.t()) :: :ok
  def cell_gone(id) do
    Repo.update_all(from(m in open(), where: m.from_cell_id == ^id or m.to_cell_id == ^id),
      set: ended()
    )

    :ok
  end

  defp ended, do: [state: "cancelled", updated_at: now()]
  defp now, do: DateTime.utc_now(:second)

  @spec list() :: [Move.t()]
  def list,
    do:
      Repo.all(
        from m in Move,
          order_by: [desc: m.inserted_at, desc: m.id],
          preload: [:from_cell, :to_cell]
      )

  @doc "Keeps what a cell says of its moves, and answers with all it takes part in, those it has switched too."
  @spec of(Cell.t(), term()) :: {:ok, %{moves: [map()]}} | {:error, :invalid_request}
  def of(cell, said) when is_list(said) and length(said) <= 1_000 do
    said = for %{"id" => "" <> id} = s <- said, into: %{}, do: {id, s}

    mine =
      from m in Move,
        where: m.from_cell_id == ^cell.id or m.to_cell_id == ^cell.id,
        where: m.state != "cancelled",
        order_by: m.id,
        lock: "FOR UPDATE"

    {:ok, moves} =
      Repo.transaction(fn ->
        for m <- Repo.all(mine) do
          m |> heard(cell, said[m.id]) |> MoveSwitch.advance() |> told_to(cell)
        end
      end)

    {:ok, %{moves: moves}}
  end

  def of(_cell, _said), do: {:error, :invalid_request}

  # The new cell must know that it is its own before it commits it: only then may it say that it has it.
  defp heard(%{to_cell_id: id} = m, %{id: id}, %{} = said) do
    arrived = if m.state == "moved" and said["arrived"] == true, do: now()

    m
    |> Ecto.Changeset.change(said: from_new(said), arrived_at: m.arrived_at || arrived)
    |> Repo.update!()
    |> MoveSwitch.did(:to, said["ready"])
  end

  defp heard(m, _cell, %{} = said) do
    m
    |> Ecto.Changeset.change(old_said: from_old(said))
    |> Repo.update!()
    |> MoveSwitch.did(:from, said["ready"])
  end

  defp heard(m, _cell, nil), do: m

  defp from_new(said) do
    counts = for c <- @counts, n = said[c], n in 0..@highest, into: %{}, do: {c, n}
    texts = for t <- ~w(prepared_at error), into: %{}, do: {t, Cells.line(said[t])}
    stands = for s <- @stands, is_list(said["stands"]), s in said["stands"], do: s

    counts
    |> Map.merge(texts)
    |> Map.merge(%{"stands" => stands, "trunks" => trunks(said["trunks"])})
  end

  defp from_old(said) do
    names = for l <- ~w(phones carriers), into: %{}, do: {l, lines(said[l])}
    Map.put(names, "trunks", trunks(said["trunks"]))
  end

  defp trunks(list) when is_list(list) do
    for %{"id" => id, "name" => name} <- Enum.take(list, @most),
        {:ok, id} <- [Ecto.UUID.cast(id)],
        name = Cells.line(name),
        do: %{"id" => id, "name" => name}
  end

  defp trunks(_), do: nil

  defp lines(list) when is_list(list),
    do: for(l <- Enum.take(list, @most), l = Cells.line(l), do: l)

  defp lines(_), do: []

  defp told_to(m, cell) do
    m = Repo.preload(m, [:from_cell, :to_cell])
    told = %{id: m.id, organization: m.organization_id, state: m.state, try: m.try}

    if m.to_cell_id == cell.id,
      do:
        Map.merge(told, %{
          role: "in",
          peer: m.from_cell.name,
          address: m.from_cell.address,
          trunks: m.trunks,
          hold: m.held_at != nil
        }),
      else:
        Map.merge(told, %{
          role: "out",
          peer: m.to_cell.name,
          certificate: m.to_cell.fingerprint,
          hold: m.ready_at != nil,
          end_calls: MoveSwitch.ends_calls?(m)
        })
  end

  defp open, do: from(m in Move, where: m.state in ["preparing", "moving"])
  defp joined, do: from(c in Cell, where: not is_nil(c.joined_at) and is_nil(c.removed_at))
end
