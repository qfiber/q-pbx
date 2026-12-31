defmodule QPBX.Directory.Moves do
  @moduledoc """
  On the directory: which company goes from which cell to which (`docs/MOVES.md`). Both cells ask for theirs every minute
  (`QPBX.Moves.Follow`); the old one lets the other read this company, known by its certificate and the move's id, for as
  long as it is on that list. The data goes from cell to cell, never through here.
  """
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Directory.{Cell, Cells, Entry, Move}
  alias QPBX.Repo

  @counts ~w(rows_total rows_done files_total files_done files_missing)
  @highest 1_000_000_000_000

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
        audit(actor, "directory.move_started", move)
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
        audit(actor, "directory.move_cancelled", move)
        move
      else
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

  defp ended, do: [state: "cancelled", updated_at: DateTime.utc_now(:second)]

  @spec list() :: [Move.t()]
  def list,
    do:
      Repo.all(
        from m in Move,
          order_by: [desc: m.inserted_at, desc: m.id],
          preload: [:from_cell, :to_cell]
      )

  @doc "Keeps what a cell says of the moves into it, and answers with all it takes part in."
  @spec of(Cell.t(), term()) :: {:ok, %{moves: [map()]}} | {:error, :invalid_request}
  def of(cell, said) when is_list(said) and length(said) <= 1_000 do
    said = for s <- said, {:ok, id, fields} <- [told(s)], into: %{}, do: {id, fields}

    mine =
      from m in open(),
        where: m.from_cell_id == ^cell.id or m.to_cell_id == ^cell.id,
        preload: [:from_cell, :to_cell]

    moves =
      for %{id: id} = m <- Repo.all(mine) do
        if m.to_cell_id == cell.id and said[id] not in [nil, m.said],
          do: Repo.update_all(from(x in Move, where: x.id == ^id), set: [said: said[id]])

        told_to(m, cell)
      end

    {:ok, %{moves: moves}}
  end

  def of(_cell, _said), do: {:error, :invalid_request}

  defp told_to(%{to_cell_id: id} = m, %{id: id}),
    do: %{
      id: m.id,
      organization: m.organization_id,
      role: "in",
      peer: m.from_cell.name,
      address: m.from_cell.address
    }

  defp told_to(m, _cell),
    do: %{
      id: m.id,
      organization: m.organization_id,
      role: "out",
      peer: m.to_cell.name,
      certificate: m.to_cell.fingerprint
    }

  defp told(%{"id" => id} = said) do
    with {:ok, id} <- Ecto.UUID.cast(id) do
      counts = for c <- @counts, n = said[c], n in 0..@highest, into: %{}, do: {c, n}
      texts = for t <- ~w(prepared_at error), into: %{}, do: {t, Cells.line(said[t])}
      {:ok, id, Map.merge(counts, texts)}
    end
  end

  defp told(_), do: :error

  defp open, do: from(m in Move, where: m.state == "preparing")
  defp joined, do: from(c in Cell, where: not is_nil(c.joined_at) and is_nil(c.removed_at))

  defp audit(actor, action, move) do
    details = %{
      organization: move.organization_id,
      from: move.from_cell.name,
      to: move.to_cell.name
    }

    {:ok, _} = Core.audit(actor, action, move.from_cell, details)
  end
end
