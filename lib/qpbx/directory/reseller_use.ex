defmodule QPBX.Directory.ResellerUse do
  @moduledoc """
  A reseller's use of its limits over all cells (G-6). With its heartbeat a cell counts the companies, extensions
  and numbers of each copied reseller; the directory keeps the last counts beside the cells a reseller may be in
  (`ResellerCell`) and answers what each has elsewhere, which the cell's own checks add (`QPBX.Core.ResellerUse`).
  """
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Core.Reseller
  alias QPBX.Directory
  alias QPBX.Directory.{Cell, Cells, ResellerCell}
  alias QPBX.Repo

  # As many as in the heartbeat's other lists.
  @most 500
  # A number that every sum of an honest cell's stays under, and an integer column holds.
  @highest 1_000_000_000
  @none %{tenants: 0, extensions: 0, numbers: 0}
  @types %{id: :binary_id, tenants: :integer, extensions: :integer, numbers: :integer}

  @type t :: %{
          tenants: non_neg_integer(),
          extensions: non_neg_integer(),
          numbers: non_neg_integer()
        }

  ## On the directory

  @doc """
  Keeps a cell's counts, of the resellers that may be in it only, and answers for each of those what it has in the
  other cells: `{:ok, counts}` or `{:error, reason}`, `:busy` while another request of the cell is at it.
  """
  @spec counted(Cell.t(), term()) ::
          {:ok, [map()]} | {:error, :invalid_request | :busy | :unknown_cell}
  def counted(cell, counts) do
    case read(counts) do
      {:ok, []} ->
        Cells.alone(cell, fn _ -> {:ok, []} end)

      # Not beside its removal or a change of who may be in it.
      {:ok, rows} ->
        Cells.alone(cell, &{:ok, keep(&1, rows)})

      :error ->
        {:error, :invalid_request}
    end
  end

  defp keep(%{id: cell_id}, rows) do
    {_, ids} =
      Repo.update_all(
        from(rc in ResellerCell,
          join: v in values(rows, @types),
          on: v.id == rc.reseller_id,
          where: rc.cell_id == ^cell_id,
          update: [
            set: [tenants: v.tenants, extensions: v.extensions, numbers: v.numbers]
          ],
          select: rc.reseller_id
        ),
        []
      )

    others = from rc in ResellerCell, where: rc.cell_id != ^cell_id
    here = Core.reseller_use_here(ids)

    for {id, others} <- reported(others, ids),
        do:
          others
          |> add(here[id])
          |> Map.new(fn {k, n} -> {k, min(n, @highest)} end)
          |> Map.put(:id, id)
  end

  defp reported(cells, ids) do
    sums =
      from rc in cells,
        where: rc.reseller_id in ^ids,
        group_by: rc.reseller_id,
        select:
          {rc.reseller_id,
           %{
             tenants: sum(rc.tenants),
             extensions: sum(rc.extensions),
             numbers: sum(rc.numbers)
           }}

    Map.merge(Map.new(ids, &{&1, @none}), Map.new(Repo.all(sums)))
  end

  @doc "What these resellers use over all cells, by id; on an installation in no directory what they have here."
  @spec all([Reseller.t()]) :: %{String.t() => t()}
  def all(resellers) do
    ids = Enum.map(resellers, & &1.id)

    elsewhere =
      if Directory.enabled?(),
        do: reported(ResellerCell, ids),
        else: Map.new(resellers, &{&1.id, Core.reseller_use_elsewhere(&1)})

    Map.merge(Core.reseller_use_here(ids), elsewhere, fn _id, here, there -> add(here, there) end)
  end

  defp add(a, b), do: Map.merge(a, b, fn _kind, x, y -> x + y end)

  ## In a cell

  @doc "The counts for its heartbeats, in lists the directory takes."
  @spec lists() :: [[map()]]
  def lists do
    for ids <- Enum.chunk_every(Core.copied_reseller_ids(), @most),
        do: for({id, use} <- Core.reseller_use_here(ids), do: Map.put(use, :id, id))
  end

  @doc """
  Keeps the directory's answer; nothing of it unless all is proper and about those it was asked about. One it does not
  name may not be in this cell, and has nothing elsewhere that counts here.
  """
  @spec take([map()], term()) :: :ok
  def take(asked, answer) do
    with {:ok, rows} <- read(answer),
         uses = Map.new(rows, &Map.pop!(&1, :id)),
         ids = Enum.map(asked, & &1.id),
         [] <- Map.keys(uses) -- ids do
      ids |> Map.new(&{&1, @none}) |> Map.merge(uses) |> Core.put_reseller_use_elsewhere()
    else
      # Also a directory of an older release.
      _ -> :ok
    end
  end

  defp read(counts) when is_list(counts) and length(counts) <= @most do
    rows =
      for %{"id" => id, "tenants" => t, "extensions" => e, "numbers" => n} <- counts,
          t in 0..@highest and e in 0..@highest and n in 0..@highest,
          {:ok, id} <- [Ecto.UUID.cast(id)],
          do: %{id: id, tenants: t, extensions: e, numbers: n}

    if length(rows) == length(counts), do: {:ok, Enum.uniq_by(rows, & &1.id)}, else: :error
  end

  defp read(_), do: :error
end
