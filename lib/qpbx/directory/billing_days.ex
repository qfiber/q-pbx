defmodule QPBX.Directory.BillingDays do
  @moduledoc """
  The directory asks its cells for their companies' days and keeps them for the statements (`docs/BILLING.md`, Over several
  cells): every hour (`Collect`), one cell after the other, what each has not given yet. A cell bills its own companies
  only: one whose days came from another cell, or that the index has in another, one of a reseller that may not be in it,
  or on a plan the directory does not have is left out, and the month waits until that is settled. One that moved (`Moves`)
  is billed from each of its cells, the day of the switch from the new one. Those on plans or under
  resellers of its own it names: it bills them itself for the whole month.
  """
  require Logger
  import Ecto.Query
  alias QPBX.{Billing, Directory, Repo}
  alias QPBX.Directory.{Cell, Entry, Moves, Questions, Resellers}

  # Named when they are left out; the others are counted.
  @named 5
  # A cell begins no further month after this in a round; the next one goes on from there. A month of 1,000 companies
  # takes seconds.
  @most_ms 300_000

  @doc "Asks every joined cell; one that fails holds up none of the others."
  @spec collect(Date.t(), non_neg_integer()) :: :ok
  def collect(today \\ Date.utc_today(), most_ms \\ @most_ms) do
    cells = if Directory.enabled?(), do: Directory.joined_cells(), else: []
    Enum.each(cells, &collect(&1, today, most_ms))
  end

  @doc "Drops the days of a removed cell (`QPBX.Billing.LeftOver`), audited."
  @spec drop(map(), term()) :: {:ok, map()} | {:error, term()}
  def drop(cell, actor) do
    Repo.transaction(fn ->
      # None gives days meanwhile (`while_joined/2`): it may be this one under another name.
      Repo.all(from c in Cell, where: is_nil(c.removed_at), order_by: c.id, lock: "FOR UPDATE")
      {:ok, dropped} = Billing.drop_days(cell, actor)
      dropped
    end)
  end

  defp collect(cell, today, most_ms) do
    with :ok <- while_joined(cell, fn -> open(cell, today) end),
         {:error, text} <- safely(cell, today, most_ms),
         do: while_joined(cell, fn -> Billing.cell_gave_none(cell.id, text) end)
  end

  # Known even when it never answers.
  defp open(cell, today) do
    joined = cell.joined_at |> DateTime.to_date() |> Date.beginning_of_month()
    Billing.open_cell_months(cell, joined, today)
    Resellers.note(cell, today)
  end

  # Keeps something of the cell, unless it was removed since: its months are settled then.
  defp while_joined(%{id: id} = cell, keep) do
    {_, result} =
      Repo.transaction(fn ->
        joined = from c in Cell, where: c.id == ^id and is_nil(c.removed_at), lock: "FOR UPDATE"

        with nil <- Repo.one(joined), do: Repo.rollback({:error, "#{cell.name} was removed"})
        with {:error, _} = error <- keep.(), do: Repo.rollback(error)
      end)

    result
  end

  defp safely(cell, today, most_ms) do
    collect_from(cell, today, System.monotonic_time(:millisecond) + most_ms)
  rescue
    e ->
      Logger.error("directory: days of #{cell.name}: #{Exception.message(e)}")
      {:error, "its days could not be kept; see the log"}
  end

  defp collect_from(cell, today, deadline) do
    # Of no days: since when it is billed here, which decides what to ask for.
    # And, when an admin refused months it says are billed here, that they are its own.
    own_before = if month = Billing.cell_own_before(cell.id), do: %{own_before: month}, else: %{}

    with {:ok, answer} <- ask(cell, Date.add(today, -1), Date.add(today, -2), own_before),
         :ok <-
           while_joined(cell, fn ->
             Billing.cell_billed_since(cell, answer.since, today)
             Billing.approved_in_cell(cell.id, answer.approved)
             Billing.cell_discounts(cell.id, answer.discounts, Moves.through(cell.id))
           end),
         do: months(cell, today, [], deadline)
  end

  defp months(cell, today, done, deadline) do
    with {month, from, to} <- Billing.wanted_days(cell.id, today, done),
         :ok <- days(cell, month, from, to, %{}),
         true <- System.monotonic_time(:millisecond) < deadline do
      months(cell, today, [month | done], deadline)
    else
      {:error, _} = error -> error
      _ -> :ok
    end
  end

  defp days(cell, month, from, to, refused) do
    with {:ok, %{through: through} = answer} <- ask(cell, from, to),
         :gt <- Date.compare(through, Date.add(from, -1)) do
      moved = answer.days |> Enum.map(& &1.tenant_id) |> Enum.uniq() |> Moves.moved()
      {days, refused} = sort_out(cell, month, answer.days, refused, moved)
      whole? = not Date.before?(through, to)

      {days, yielding} =
        Enum.split_with(days, &(in_cell(moved[&1.tenant_id], &1.day) in [nil, cell.id]))

      taken = %{
        days: days,
        yielding: yielding,
        moved: Map.keys(moved),
        own: answer.own,
        refused: text(refused),
        whole?: whole?
      }

      kept = while_joined(cell, fn -> take(cell, month, {from, through}, taken, answer) end)

      if kept == :ok and not whole?,
        do: days(cell, month, Date.add(through, 1), to, refused),
        else: kept
    else
      {:error, _} = error -> error
      _ -> {:error, "it did not give the days from #{from} on"}
    end
  end

  defp take(cell, month, range, taken, answer) do
    with :ok <- Billing.take_days(cell.id, month, range, taken),
         do: Billing.approved_in_cell(cell.id, answer.approved)
  end

  defp ask(cell, from, to, more \\ %{}) do
    range = %{from: Date.to_iso8601(from), to: Date.to_iso8601(to)}
    Questions.ask_cell(cell, "days", Map.merge(range, more))
  end

  # The cell a company that moved was in at the end of that day: both have the day of the switch, the new one with its
  # calls before it too. The day may end 12 hours after it does in UTC.
  # shortcut: moved twice within two days, the day between may be billed without its last calls; ask the cells for the
  # time zone if that happens.
  defp in_cell(nil, _day), do: nil

  defp in_cell([{_, first, _} | _] = moves, day) do
    ended = DateTime.new!(Date.add(day, 1), ~T[12:00:00])

    Enum.reduce(moves, first, fn {at, _, to}, cell ->
      if DateTime.before?(at, ended), do: to, else: cell
    end)
  end

  ## Which of them it may bill

  defp sort_out(cell, month, days, refused, moved) do
    ids = days |> Enum.map(& &1.tenant_id) |> Enum.uniq()
    plans = MapSet.new(Billing.billable_plans())
    resellers = Resellers.noted(cell, month)
    elsewhere = elsewhere(cell, ids, moved)

    Enum.reduce(days, {[], refused}, fn day, {kept, refused} ->
      reason =
        cond do
          day.tenant_id in elsewhere ->
            "in another cell"

          day.reseller_id && !resellers[day.reseller_id] ->
            "of a reseller that may not be in this cell"

          day.plan_id not in plans ->
            "on a plan the directory does not have"

          true ->
            nil
        end

      if reason,
        do:
          {kept,
           Map.update(
             refused,
             reason,
             MapSet.new([day.tenant_name]),
             &MapSet.put(&1, day.tenant_name)
           )},
        else: {[Map.put(day, :reseller_name, resellers[day.reseller_id]) | kept], refused}
    end)
  end

  # Once its days came from one cell it is that cell's, for as long as the directory knows that cell. Before that the
  # index decides, where a cell may claim any company: one that two claim is nobody's here. One that is in no index was
  # deleted meanwhile.
  defp elsewhere(%Cell{id: cell_id}, ids, moved) do
    known = MapSet.new([nil | Repo.all(from c in Cell, select: c.id)])

    given =
      ids
      |> Billing.cells_of_days()
      |> Map.new(fn {id, of} -> {id, Enum.filter(of, &(&1 in known))} end)

    claimed =
      from(e in Entry,
        where: e.organization_id in ^ids and e.cell_id != ^cell_id,
        distinct: true,
        select: e.organization_id
      )
      |> Repo.all()
      |> MapSet.new()

    Enum.filter(ids, fn id ->
      case {moved[id], given[id]} do
        {[_ | _] = moves, _} -> not in_any?(moves, cell_id)
        {nil, none} when none in [nil, []] -> id in claimed
        {nil, cells} -> cells != [cell_id]
      end
    end)
    |> MapSet.new()
  end

  defp in_any?(moves, cell_id), do: Enum.any?(moves, fn {_, a, b} -> cell_id in [a, b] end)

  defp text(refused) when refused == %{}, do: nil

  defp text(refused) do
    Enum.map_join(refused, "; ", fn {reason, names} ->
      more = MapSet.size(names) - @named
      named = names |> Enum.take(@named) |> Enum.join(", ")
      "#{reason}: #{named}#{if more > 0, do: " and #{more} more"}"
    end)
  end
end
