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
  @stands ~w(plan reseller emergency trunk_address certificate)
  @most 1_000
  # The old cell's copy stays while the new one was not heard of for so long.
  @fresh_minutes 10

  @spec start(String.t(), String.t(), term()) ::
          {:ok, Move.t()} | {:error, :not_found | :same_cell | :busy | :old_copy}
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
           {:busy, false} <- {:busy, busy?(id, [from.id, to.id])},
           {:old_copy, false} <- {:old_copy, old_copy?(id, to.id)} do
        # Back to a cell that still keeps its copy: that one goes first.
        ask_removal(
          from m in kept(), where: m.organization_id == ^id and m.from_cell_id == ^to.id
        )

        move = Repo.insert!(%Move{organization_id: id, from_cell: from, to_cell: to})
        MoveSwitch.audit(actor, "directory.move_started", move)
        move
      else
        {:same, true} -> Repo.rollback(:same_cell)
        {:busy, true} -> Repo.rollback(:busy)
        {:old_copy, true} -> Repo.rollback(:old_copy)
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

  # Further on only once the cell before has nothing of it left, late records included: else it would hear of two moves.
  defp old_copy?(id, to_id) do
    Repo.exists?(
      from m in Move,
        join: c in assoc(m, :from_cell),
        where: m.organization_id == ^id and m.state == "moved" and is_nil(m.removed_at),
        where: m.from_cell_id != ^to_id and is_nil(c.removed_at)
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

  @doc "The old cell's copy is removed as soon as it asks again, not only after `move_keep_days`."
  @spec remove_copy(String.t(), term()) :: {:ok, Move.t()} | {:error, :not_found}
  def remove_copy(id, actor) do
    Repo.transaction(fn ->
      with {:ok, id} <- Ecto.UUID.cast(id),
           {1, [move]} <- ask_removal(from m in kept(), where: m.id == ^id, select: m) do
        MoveSwitch.audit(actor, "directory.move_copy_removal", move)
        Repo.preload(move, [:from_cell, :to_cell])
      else
        _ -> Repo.rollback(:not_found)
      end
    end)
  end

  defp ask_removal(moves), do: Repo.update_all(moves, set: [remove_asked: true])

  # In the new cell, and still a copy in the old one.
  defp kept,
    do:
      from(m in Move,
        where: m.state == "moved" and not is_nil(m.arrived_at) and is_nil(m.removed_at)
      )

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

  @doc "The name in its address and the cell of each of these companies that is in one."
  @spec places([String.t()]) :: %{String.t() => %{name: String.t(), cell: String.t()}}
  def places(organization_ids) do
    Repo.all(
      from e in Entry,
        join: c in assoc(e, :cell),
        where: e.kind == "slug" and e.organization_id in ^organization_ids,
        select: {e.organization_id, %{name: e.value, cell: c.name}}
    )
    |> Map.new()
  end

  @doc "Those of these companies that moved, each with its moves, the first one first: when, and from which cell to which."
  @spec moved([String.t()]) :: %{String.t() => [{DateTime.t(), String.t(), String.t()}]}
  def moved(organization_ids) do
    Repo.all(
      from m in Move,
        where: m.state == "moved" and m.organization_id in ^organization_ids,
        order_by: [m.moved_at, m.inserted_at],
        select: {m.organization_id, {m.moved_at, m.from_cell_id, m.to_cell_id}}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  @doc "The companies that came into this cell or left it: the cell each is in now, and the others it was in."
  @spec through(String.t()) :: %{String.t() => {String.t(), [String.t()]}}
  def through(cell_id) do
    Repo.all(
      from m in Move,
        where: m.state == "moved" and (m.from_cell_id == ^cell_id or m.to_cell_id == ^cell_id),
        distinct: true,
        select: m.organization_id
    )
    |> moved()
    |> Map.new(fn {id, moves} ->
      {_, _, now} = List.last(moves)

      {id,
       {now,
        moves |> Enum.flat_map(&[elem(&1, 1), elem(&1, 2)]) |> Enum.uniq() |> List.delete(now)}}
    end)
  end

  @doc """
  Keeps what a cell says of its moves, and answers with all it takes part in: those switched too, for the new cell until the old
  one removed its copy or was removed itself, and for the old one for good (restored from a backup, it has the company again), unless the
  company came back there.
  """
  @spec of(Cell.t(), term()) :: {:ok, %{moves: [map()]}} | {:error, :invalid_request}
  def of(cell, said) when is_list(said) and length(said) <= 1_000 do
    said = for %{"id" => "" <> id} = s <- said, into: %{}, do: {id, s}

    {:ok, moves} =
      Repo.transaction(fn ->
        for m <- Repo.all(mine(cell)) do
          m |> heard(cell, said[m.id]) |> MoveSwitch.advance() |> told_to(cell)
        end
      end)

    {:ok, %{moves: moves}}
  end

  def of(_cell, _said), do: {:error, :invalid_request}

  defp mine(cell) do
    from m in Move,
      as: :move,
      join: f in assoc(m, :from_cell),
      # Not yet written in the new cell, it is its own all the same.
      where:
        m.from_cell_id == ^cell.id or
          (m.to_cell_id == ^cell.id and is_nil(m.removed_at) and
             (is_nil(f.removed_at) or is_nil(m.arrived_at))),
      where: m.state != "cancelled",
      where:
        is_nil(m.moved_at) or
          not exists(
            from n in Move,
              where: n.organization_id == parent_as(:move).organization_id,
              where: n.state == "moved" and n.inserted_at > parent_as(:move).inserted_at,
              where:
                n.to_cell_id == parent_as(:move).from_cell_id or
                  parent_as(:move).to_cell_id == ^cell.id
          ),
      order_by: m.id,
      lock: fragment("FOR UPDATE OF ?", m)
  end

  # The new cell must know that it is its own before it commits it: only then may it say that it has it.
  defp heard(%{to_cell_id: id} = m, %{id: id}, %{} = said) do
    # Restored from a backup of before, it no longer has it: the old cell's copy must stay.
    arrived =
      case said["arrived"] do
        true when m.state == "moved" -> m.arrived_at || now()
        false -> nil
        _ -> m.arrived_at
      end

    m
    |> Ecto.Changeset.change(
      said: from_new(said, m.said),
      arrived_at: arrived
    )
    |> Repo.update!()
    |> MoveSwitch.did(:to, said["ready"])
  end

  defp heard(%{state: "moved"} = m, _cell, %{} = said) do
    removed = if m.arrived_at && is_nil(m.removed_at) && said["removed"] == true, do: now()
    if removed, do: MoveSwitch.audit({:system, "directory"}, "directory.move_copy_removed", m)
    calls = for c <- ["calls"], n = said[c], n in 0..@highest, into: %{}, do: {c, n}
    last = for c <- ["last_call"], t = Cells.line(said[c]), into: %{}, do: {c, t}

    m
    |> Ecto.Changeset.change(
      old_said: m.old_said |> Map.merge(calls) |> Map.merge(last),
      removed_at: m.removed_at || removed
    )
    |> Repo.update!()
  end

  defp heard(m, _cell, %{} = said) do
    m
    |> Ecto.Changeset.change(old_said: from_old(said))
    |> Repo.update!()
    |> MoveSwitch.did(:from, said["ready"])
  end

  defp heard(m, _cell, nil), do: m

  defp from_new(said, before) do
    counts = for c <- @counts, n = said[c], n in 0..@highest, into: %{}, do: {c, n}
    texts = for t <- ~w(prepared_at error certificate), into: %{}, do: {t, Cells.line(said[t])}
    stands = for s <- @stands, is_list(said["stands"]), s in said["stands"], do: s

    counts
    |> Map.merge(texts)
    |> Map.merge(%{"stands" => stands, "trunks" => trunks(said["trunks"])})
    # Not looked at every time.
    |> Map.put("dns", if(is_list(said["dns"]), do: dns(said["dns"]), else: before["dns"]))
    |> Map.put("phones", phones(said["phones"]) || before["phones"])
  end

  defp dns(list) do
    for %{"name" => name, "here" => here} = d <- Enum.take(list, 10),
        name = Cells.line(name),
        do: %{"name" => name, "here" => here == true, "addresses" => lines(d["addresses"])}
  end

  defp phones(%{"online" => n, "away" => away}) when n in 0..@highest,
    do: %{"online" => n, "away" => lines(away)}

  defp phones(_), do: nil

  defp from_old(said) do
    names = for l <- ~w(phones carriers), into: %{}, do: {l, lines(said[l])}
    online = if said["online"] in 0..@highest, do: said["online"]
    Map.merge(names, %{"trunks" => trunks(said["trunks"]), "online" => online})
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
          address: m.to_cell.address,
          certificate: m.to_cell.fingerprint,
          remove: remove?(m),
          hold: m.ready_at != nil,
          end_calls: MoveSwitch.ends_calls?(m)
        })
  end

  # Only while the new cell is well: until then the copy may be needed.
  defp remove?(%{state: "moved", arrived_at: %DateTime{} = at} = m) do
    kept_for = DateTime.diff(now(), at, :day)
    seen = m.to_cell.last_seen_at

    (m.remove_asked or kept_for >= QPBX.Core.platform_limits().move_keep_days) and
      (m.removed_at != nil or
         (seen != nil and DateTime.diff(now(), seen, :minute) < @fresh_minutes))
  end

  defp remove?(_), do: false

  defp open, do: from(m in Move, where: m.state in ["preparing", "moving"])
  defp joined, do: from(c in Cell, where: not is_nil(c.joined_at) and is_nil(c.removed_at))
end
