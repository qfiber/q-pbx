defmodule QPBX.Directory.CallShares do
  @moduledoc """
  A reseller's calls at once are one limit over all cells (G-7): the directory gives each cell a share
  (`CallShare`, by the rules of `QPBX.Directory.Sharing`), and the cell's call admission goes by that alone.
  A cell reports its calls and the share it has with each heartbeat, when it gave some up, and when it needs more.
  """
  import Ecto.Query
  require Logger
  alias QPBX.{Core, Repo, Telephony}
  alias QPBX.Directory.{CallShare, Cell, Cells, Membership, ResellerCell, Sharing}

  @report [calls: :number, share: :number, grant: :number, asking: :boolean, proof: :proof]
  @answer [share: :number, grant: :number, proof: :proof]
  # As many as in the heartbeat's lists.
  @most 500
  @highest 1_000_000_000

  ## On the directory

  @doc """
  Takes a cell's reports and answers what it may have of each reseller with a limit: `{:ok, shares}` or
  `{:error, reason}`, `:busy` while another request of the cell is at it. Silent about a reseller that may not be in the cell and
  has no share there, and about one it cannot give enough yet (`Sharing.grant/5`).
  """
  @spec reported(Cell.t(), term()) ::
          {:ok, [map()]} | {:error, :invalid_request | :busy | :unknown_cell}
  def reported(cell, reports) do
    case read(reports, @report) do
      {:ok, []} ->
        {:ok, []}

      # Not beside its removal or a change of who may be in it.
      {:ok, reports} ->
        Cells.alone(cell, &{:ok, settle(&1, reports)})

      :error ->
        {:error, :invalid_request}
    end
  end

  # One cell at a time for each reseller.
  defp settle(cell, reports) do
    now = DateTime.utc_now()
    reports = Map.new(reports, &{&1.id, &1})
    limits = reports |> Map.keys() |> Core.lock_reseller_limits()
    rows = rows(Map.keys(reports))

    asked =
      for {id, limit} <- limits,
          {[row], others} <- [Enum.split_with(rows[id] || [], &(&1.cell_id == cell.id))],
          do: {row, others, limit, Map.put(reports[id], :given, given(cell, row, reports[id]))}

    warn(cell, Enum.count(asked, fn {row, _, _, r} -> r.grant > row.grant and r.given == nil end))

    settled =
      for {row, others, limit, report} <- asked,
          do: row |> Sharing.heard(report, now) |> settle(others, limit, now, report.grant == 0)

    keep(for {row, _} <- settled, do: Map.drop(row, [:chosen, :companies]))

    for {row, share} <- settled,
        share,
        do: %{id: row.reseller_id, share: share, grant: row.grant, proof: proof(cell, row)}
  end

  defp warn(_cell, 0), do: :ok

  defp warn(cell, n),
    do:
      Logger.warning(
        "directory: cell #{cell.name} reports #{n} share numbers it was not given: ignored"
      )

  defp settle(row, _others, nil, _now, _new?), do: {%{row | waiting_at: nil}, nil}

  # A larger one, no other limit than none, would be refused by the cell with all it was told.
  defp settle(row, others, limit, now, new?),
    do: Sharing.grant(row, others, min(limit, @highest), now, new?)

  # By reseller: of the cells it may be in, also one never heard of, and of those that still have a share.
  defp rows(ids) do
    chosen =
      Repo.all(
        from rc in ResellerCell,
          where: rc.reseller_id in ^ids,
          select: {{rc.reseller_id, rc.cell_id}, rc.tenants > 0}
      )

    chosen = Map.new(chosen)
    kept = Repo.all(from s in CallShare, where: s.reseller_id in ^ids)

    new =
      Map.new(chosen, fn {{r, c} = key, _} -> {key, %CallShare{reseller_id: r, cell_id: c}} end)

    new
    |> Map.merge(Map.new(kept, &{{&1.reseller_id, &1.cell_id}, &1}))
    |> Enum.map(fn {key, row} ->
      row
      |> Map.take(CallShare.__schema__(:fields))
      |> Map.merge(%{chosen: is_map_key(chosen, key), companies: chosen[key] || false})
    end)
    |> Enum.group_by(& &1.reseller_id)
  end

  defp keep(rows) do
    Repo.insert_all(CallShare, rows,
      on_conflict: {:replace_all_except, [:reseller_id, :cell_id]},
      conflict_target: [:reseller_id, :cell_id]
    )
  end

  # With each answer: the most the cell may believe it has with this number, and a keyed hash of that. Sent back, it
  # tells a directory with older data what it gave, to the cell as it joined last.
  defp proof(cell, row) do
    secret = Application.fetch_env!(:qpbx, :token_secret)

    joined = {cell.id, cell.fingerprint}
    of = :erlang.term_to_binary({"call_share", row.reseller_id, joined, row.share, row.grant})

    hash = :hmac |> :crypto.mac(:sha256, secret, of) |> Base.encode16(case: :lower)
    "#{row.share}.#{hash}"
  end

  defp given(cell, row, %{grant: grant, proof: proof}) when grant > row.grant do
    with [share, _] <- String.split(proof || "", "."),
         {share, ""} <- Integer.parse(share),
         true <-
           Plug.Crypto.secure_compare(proof, proof(cell, %{row | share: share, grant: grant})) do
      share
    else
      _ -> nil
    end
  end

  defp given(_cell, _row, _report), do: nil

  @doc "A reseller's calls in progress and share in each cell that reported, as it said last, by its name."
  @spec of(String.t()) :: [%{cell: String.t(), used: integer(), share: integer()}]
  def of(reseller_id) do
    Repo.all(
      from s in CallShare,
        join: c in Cell,
        on: c.id == s.cell_id,
        where: s.reseller_id == ^reseller_id,
        order_by: c.name,
        select: %{cell: c.name, used: s.used, share: s.share}
    )
  end

  ## In a cell, in the heartbeat's process on its leader, where the calls are

  @doc "With each heartbeat: reports every copied reseller and takes the answer."
  @spec beat() :: :ok
  def beat, do: exchange(held())

  @doc "Between two: only those that need more."
  @spec ask() :: :ok
  def ask, do: held() |> Enum.filter(&Sharing.near?/1) |> exchange()

  @doc """
  Gives call admission the shares as the database has them, and returns the directory's resellers with their calls and whether
  one was `refused` since the last report.
  Before every report: a share lowered in the database only must not be reported while calls still go by the old one.
  """
  @spec held() :: [map()]
  def held do
    rows = Core.reseller_call_shares()
    :ok = Telephony.put_call_shares(Map.new(rows, &{&1.id, &1.share}))

    for %{copied: true, id: id} = r <- rows do
      Map.merge(r, %{
        refused: Telephony.reseller_refused?(id),
        calls: Telephony.reseller_calls(id)
      })
    end
  end

  # What was given up is reported at once: only then another cell can have it.
  defp exchange(rows) do
    lowered = tell(rows)
    if lowered != [], do: held() |> Enum.filter(&(&1.id in lowered)) |> tell()
    :ok
  end

  # Ids of the resellers with a lower share than before. A directory that is down, or of an older release, changes none.
  defp tell(rows) do
    for asked <- Enum.chunk_every(rows, @most),
        {:ok, reply} <- [
          Membership.ask("/directory/shares", %{shares: Enum.map(asked, &report/1)})
        ],
        :ok = Telephony.clear_reseller_refused(for %{refused: true, id: id} <- asked, do: id),
        {had, told} <- answered(asked, reply["shares"]),
        take(had, told) == :lower,
        do: had.id
  end

  # Calls in progress over the share are still its own: no other cell may have them yet.
  defp report(r) do
    %{
      id: r.id,
      calls: r.calls,
      share: max(r.share || 0, r.calls),
      grant: r.grant,
      asking: Sharing.near?(r),
      proof: r.proof
    }
  end

  # Nothing of it unless all is proper and about those it was asked about.
  defp answered(asked, answer) do
    asked = Map.new(asked, &{&1.id, &1})

    with {:ok, told} <- read(answer, @answer),
         true <- Enum.all?(told, &is_map_key(asked, &1.id)) do
      for t <- told, do: {asked[t.id], t}
    else
      _ -> []
    end
  end

  defp take(%{id: id} = had, told) do
    now = Sharing.hold(had, Map.delete(told, :id))
    # Lower before it is kept and reported: no call starts in between.
    :ok = Telephony.put_call_shares(%{id => min(had.share, now.share)})
    kept? = Core.put_reseller_call_share(had, now)
    :ok = Telephony.put_call_shares(%{id => if(kept?, do: now.share, else: had.share)})
    # Any number is less than nil, never told.
    if kept? and now.share < had.share, do: :lower
  end

  ## Both

  # Each with its id and these fields, or :error.
  defp read(list, fields) when is_list(list) and length(list) <= @most do
    rows =
      for %{"id" => id} = row <- list,
          {:ok, id} <- [Ecto.UUID.cast(id)],
          Enum.all?(fields, fn {name, kind} -> valid?(kind, row[to_string(name)]) end),
          do:
            Map.new(fields, fn {name, _} -> {name, row[to_string(name)]} end) |> Map.put(:id, id)

    if length(rows) == length(list), do: {:ok, Enum.uniq_by(rows, & &1.id)}, else: :error
  end

  defp read(_, _), do: :error

  defp valid?(:number, n), do: is_integer(n) and n in 0..@highest
  defp valid?(:boolean, b), do: is_boolean(b)
  # nil: from a cell that was never told a share.
  defp valid?(:proof, p), do: is_nil(p) or (is_binary(p) and byte_size(p) <= 100)
end
