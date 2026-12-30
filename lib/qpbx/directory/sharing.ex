defmodule QPBX.Directory.Sharing do
  @moduledoc """
  The rules by which a reseller's calls at once are shared out between cells, without a database
  (`QPBX.Directory.CallShares` keeps and sends what they decide). What makes the shares never add up to more than
  the limit, whatever message is lost, late or repeated:

    * the directory's row is raised before the cell is told, with the next grant number (`grant/5`);
    * a cell takes more only with a number it has not had (`hold/2`);
    * the row goes down only on a report with the row's own number (`heard/3`): no raise is still on its way.
  """

  # Seconds without a report, more than two heartbeats, after which a cell's share is only kept for it.
  @silent 150
  # Seconds a cell new here is told nothing at most: another may hold the whole limit for good.
  @wait 300

  @type row :: %{
          cell_id: String.t(),
          share: non_neg_integer(),
          grant: non_neg_integer(),
          used: non_neg_integer(),
          asking: boolean(),
          raised_at: DateTime.t() | nil,
          heard_at: DateTime.t() | nil,
          waiting_at: DateTime.t() | nil,
          chosen: boolean(),
          companies: boolean()
        }

  ## On the directory

  @doc """
  The row after the cell's report. A higher number than the row's: the directory's data is older than the truth, and
  `given` is the share it gave with that number (nil: it never did, and the report's share counts for nothing).
  """
  @spec heard(row(), map(), DateTime.t()) :: row()
  def heard(row, report, now) do
    # One without a share asks until it gets one, not only until its next report.
    asking = report.asking or (row.asking and row.share == 0)
    row = %{row | used: report.calls, asking: asking, heard_at: now}

    cond do
      report.grant > row.grant and report.given != nil ->
        %{row | share: min(report.share, report.given), grant: report.grant}

      report.grant == row.grant ->
        %{row | share: min(row.share, report.share)}

      true ->
        row
    end
  end

  @doc """
  `{row, share}`: the row, raised towards its target as far as the `others` leave room, and what to tell the cell; nil: nothing,
  to one `new` here, which goes by the whole limit, until there is room for its calls and one more, for five minutes at most.
  """
  @spec grant(row(), [row()], non_neg_integer(), DateTime.t(), boolean()) ::
          {row(), non_neg_integer() | nil}
  def grant(row, others, limit, now, new?) do
    rows = [row | others]
    targets = targets(limit, rows, now)
    target = targets[row.cell_id]

    # Not what is free for one that has waited longer: it may report only later.
    waiting =
      Enum.count(others, fn r ->
        r.share == 0 and needs?(r) and Map.get(targets, r.cell_id, 0) > 0 and turn(r) < turn(row)
      end)

    share = min(target, row.share + limit - Enum.sum_by(rows, & &1.share) - waiting)

    row =
      if share > row.share,
        do: %{row | share: share, grant: row.grant + 1, raised_at: now},
        else: row

    told = min(target, row.share)

    cond do
      not new? -> {%{row | waiting_at: nil}, told}
      told >= min(target, row.used + 1) -> {row, told}
      true -> wait(%{row | waiting_at: row.waiting_at || now}, told, now)
    end
  end

  defp wait(row, told, now),
    do: {row, if(DateTime.diff(now, row.waiting_at) >= @wait, do: told)}

  @doc """
  What each cell heard of lately should have, together at most what the silent ones leave: one for each that needs it, by
  `turn/1`; its calls in progress; what is free, evenly to those that ask; the rest evenly to those with companies.
  No cell counts more calls than its share, whatever it says. A cell the reseller may not be in any more keeps what it has while
  nobody asks for it, and gets no more.
  """
  @spec targets(non_neg_integer(), [row()], DateTime.t()) :: %{String.t() => non_neg_integer()}
  def targets(limit, rows, now) do
    {live, silent} =
      Enum.split_with(rows, &(&1.heard_at && DateTime.diff(now, &1.heard_at) < @silent))

    left = max(limit - Enum.sum_by(silent, & &1.share), 0)

    first =
      live
      |> Enum.filter(&keeps_one?/1)
      |> Enum.sort_by(&turn/1)
      |> Enum.take(left)
      |> Map.new(&{&1.cell_id, 1})

    targets = live |> Map.new(&{&1.cell_id, 0}) |> Map.merge(first)

    {_, targets} =
      Enum.reduce(
        [:used, :asked, :kept, :spread],
        {left - map_size(first), targets},
        fn stage, {left, targets} ->
          needs = for r <- live, do: {r.cell_id, upto(stage, r, limit) - targets[r.cell_id]}
          deal(needs, left, targets)
        end
      )

    targets
  end

  # How many a cell should have after each stage, if there are enough.
  defp upto(:used, r, _limit), do: min(r.used, r.share)
  defp upto(:asked, %{chosen: true, asking: true}, limit), do: limit
  defp upto(:kept, %{chosen: false, share: share}, _limit), do: share
  defp upto(:spread, %{chosen: true, companies: true}, limit), do: limit
  defp upto(_stage, _r, _limit), do: 0

  defp keeps_one?(%{chosen: false, share: share}), do: share > 0
  defp keeps_one?(r), do: r.companies or needs?(r)

  defp needs?(r), do: r.used > 0 or (r.chosen and r.asking)

  # When the limit has not one for each: who waits, the longest first; who needs its one, the last raised first, so
  # each has its turn; then who has one, so that idle cells do not pass it around.
  defp turn(r) do
    raised = if r.raised_at, do: DateTime.to_unix(r.raised_at, :microsecond), else: 0

    cond do
      needs?(r) and r.share == 0 -> {0, raised, r.cell_id}
      needs?(r) -> {1, -raised, r.cell_id}
      r.share > 0 -> {2, 0, r.cell_id}
      true -> {3, 0, r.cell_id}
    end
  end

  # The smallest needs first: nobody gets more than an even part while another lacks one.
  defp deal(needs, left, targets) do
    needs =
      needs |> Enum.filter(&(elem(&1, 1) > 0)) |> Enum.sort_by(fn {id, need} -> {need, id} end)

    {left, 0, targets} =
      Enum.reduce(needs, {left, length(needs), targets}, fn {id, need}, {left, n, targets} ->
        part = min(need, div(left, n))
        {left - part, n - 1, Map.update!(targets, id, &(&1 + part))}
      end)

    {left, targets}
  end

  ## In a cell

  @doc """
  What the cell has after the directory told it `told` (`share`, `grant`, `proof`): with a new number that, with its own number no more
  than it has, with an older one what it has. Calls in progress go on over it; until they end the cell reports them as its
  share. `share` nil: never told before.
  """
  @spec hold(map(), map()) :: map()
  def hold(had, told) do
    cond do
      had.share == nil or told.grant > had.grant -> told
      told.grant == had.grant -> %{told | share: min(had.share, told.share)}
      true -> Map.take(had, [:share, :grant, :proof])
    end
  end

  @doc "Whether the cell needs more now: it `refused` a call since its last report, or its share is nearly full."
  @spec near?(map()) :: boolean()
  def near?(%{limit: nil}), do: false
  def near?(%{share: nil, calls: calls}), do: calls > 0

  def near?(%{limit: limit, share: share, calls: calls, refused: refused?}) do
    share < limit and
      (refused? or (calls > 0 and share - calls <= max(1, div(limit, 20))))
  end
end
