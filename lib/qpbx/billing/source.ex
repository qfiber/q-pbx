defmodule QPBX.Billing.Source do
  @moduledoc """
  On a directory: what a cell gave of a month's days (`QPBX.Directory.BillingDays` asks for them). A month is worked out
  with the days of the cells that gave all of it, and by itself only once every cell did.
  """
  use Ecto.Schema
  import Ecto.Query
  alias QPBX.Billing.{CellDiscount, Day}
  alias QPBX.{Core, Repo}

  # How far back a cell may say the directory bills it.
  @most_months 24
  @batch 1_000
  # Of one cell in a month, as many as it gives in one answer.
  @most_companies 10_000

  @primary_key false
  schema "billing_sources" do
    field :cell_id, :binary_id, primary_key: true
    # Its first day.
    field :month, :date, primary_key: true
    field :cell, :string
    # Its days are here up to this one; `given`: all of the month's.
    field :until, :date
    field :given, :boolean, default: false
    # The cell bills this month itself: it joined later, or went before all days were given.
    field :elsewhere, :boolean, default: false

    # From before the first month the cell is known for here, by its own word: an admin decides (`Billing.Claims`), and
    # `elsewhere` is then one that was refused.
    field :claimed, :boolean, default: false
    # In the drafts made last.
    field :drafted, :boolean, default: false

    # Ids of cells that gave the month whole with companies this one gives too: theirs stay. The same cell before it was
    # removed and joined anew, maybe under another name.
    field :behind, {:array, :binary_id}, default: []
    # Why it gave no days when asked last, and which companies it gave cannot be billed.
    field :error, :string
    field :refused, :string
    # The day an older month was asked for last.
    field :asked, :date
    # How many companies the cell bills itself, on plans or under resellers of its own.
    field :own, :integer, default: 0
  end

  @type t :: %__MODULE__{}
  @type cell :: %{:id => String.t(), :name => String.t(), optional(atom()) => term()}
  @type answer :: %{
          days: [map()],
          yielding: [map()],
          moved: [String.t()],
          own: [String.t()],
          refused: String.t() | nil,
          whole?: boolean()
        }

  ## The days, as they come

  @doc "The cell is billed here from `since` (the first of a month) on, as far as anybody knows yet."
  @spec open(cell(), Date.t(), Date.t()) :: :ok
  def open(cell, since, today) do
    Repo.insert_all(__MODULE__, months(cell, since, Date.beginning_of_month(today), today),
      on_conflict: {:replace, [:cell]},
      conflict_target: [:cell_id, :month]
    )

    :ok
  end

  defp months(cell, first, last, today) do
    oldest = today |> Date.beginning_of_month() |> Date.shift(month: -@most_months)

    [first, oldest]
    |> Enum.max(Date)
    |> Stream.iterate(&Date.shift(&1, month: 1))
    |> Stream.take_while(&(not Date.after?(&1, last)))
    |> Enum.map(&%{cell_id: cell.id, month: &1, cell: cell.name})
  end

  @doc """
  The cell itself says since when. Months from before the month before it was invited or joined wait for an admin
  (`QPBX.Billing.Claims`); of those before what it says, the ones it gave are billed here all the same.
  """
  @spec since(cell(), Date.t(), Date.t()) :: :ok
  def since(cell, said, today) do
    since = Enum.max([said, earliest(cell)], Date)
    open(cell, since, today)
    claim(cell, said, since, today)

    Repo.update_all(
      from(s in unfinished(cell.id), update: [set: [error: nil, elsewhere: s.month < ^since]]),
      []
    )

    :ok
  end

  # In no draft and nothing new for one.
  defp claim(cell, said, since, today) do
    Repo.delete_all(from s in undecided(), where: s.cell_id == ^cell.id and s.month < ^said)

    rows =
      for row <- months(cell, said, Date.shift(since, month: -1), today),
          do: Map.merge(row, %{claimed: true, drafted: true})

    Repo.insert_all(__MODULE__, rows, on_conflict: :nothing)
  end

  @doc "Claimed months no admin has decided about."
  @spec undecided() :: Ecto.Query.t()
  def undecided, do: from(s in __MODULE__, where: s.claimed and not s.elsewhere)

  # Invited anew, a cell still leaves to the directory what it did not give under its old id.
  defp earliest(cell) do
    known =
      [cell.inserted_at, cell.joined_at]
      |> Enum.min(DateTime)
      |> DateTime.to_date()
      |> Date.beginning_of_month()
      |> Date.shift(month: -1)

    of_name = from s in __MODULE__, where: s.cell == ^cell.name and not s.claimed
    before = Repo.one(from s in of_name, select: min(s.month))
    Enum.min([known, before || known], Date)
  end

  defp unfinished(cell_id),
    do: from(s in __MODULE__, where: s.cell_id == ^cell_id and not s.given and not s.claimed)

  @doc """
  `{month, from, to}`, the days to ask a cell for next, not of the months in `done`; or nil. The day before yesterday is
  over in every time zone, its calls counted. A month with companies that could not be billed is asked for again from its
  first day, for as long as it has them; one before last month once a day, noted here.
  """
  @spec wanted(String.t(), Date.t(), [Date.t()]) :: {Date.t(), Date.t(), Date.t()} | nil
  def wanted(cell_id, today, done) do
    last = Date.add(today, -2)
    last_month = today |> Date.beginning_of_month() |> Date.shift(month: -1)

    from(s in waiting(cell_id),
      where: not s.elsewhere and s.month not in ^done,
      where: s.month >= ^last_month or is_nil(s.asked) or s.asked != ^today,
      order_by: s.month
    )
    |> Repo.all()
    |> Enum.find_value(fn s ->
      from = if s.refused || !s.until, do: s.month, else: Date.add(s.until, 1)
      to = Enum.min([Date.end_of_month(s.month), last], Date)
      if not Date.after?(from, to), do: {s.month, from, to}
    end)
    |> tap(fn wanted ->
      with {month, _, _} <- wanted, do: Repo.update_all(of(cell_id, month), set: [asked: today])
    end)
  end

  defp waiting(cell_id),
    do:
      from(s in __MODULE__,
        where: s.cell_id == ^cell_id and not s.claimed,
        where: not s.given or not is_nil(s.refused)
      )

  @doc """
  Keeps the days `from`..`until` of a month as a cell gave them, checked, in place of what it gave of them before; none of
  `own`, the companies it bills itself for that month. `refused`: which others it gave, and why not those; `whole?`:
  asked for from the month's first day, or nothing was refused before, and this is the last of it. `moved`: companies that
  were in several cells; each gives its days, and those in `yielding` only where no other cell gave that day. A month given whole
  stays so while it is asked for again. `{:error, text}` when it would have too many companies.
  """
  @spec take(String.t(), Date.t(), {Date.t(), Date.t()}, answer()) :: :ok | {:error, String.t()}
  def take(cell_id, month, {from, until}, answer) do
    Repo.transaction(fn ->
      s = Repo.one!(from s in of(cell_id, month), lock: "FOR UPDATE")

      Repo.delete_all(
        from d in in_month(month),
          where: d.cell_id == ^cell_id and not d.billed,
          where: (d.day >= ^from and d.day <= ^until) or d.tenant_id in ^answer.own
      )

      settled = cell_id |> settled(month) |> Map.drop(answer.moved)
      not_its = MapSet.new(answer.own ++ Map.keys(settled))
      replace = {:replace_all_except, [:tenant_id, :day, :billed]}

      for {days, on_conflict} <- [{answer.days, replace}, {answer.yielding, :nothing}],
          days = Enum.reject(days, &(&1.tenant_id in not_its)),
          batch <- Enum.chunk_every(days, @batch),
          do: insert(cell_id, batch, on_conflict)

      few_enough(cell_id, month)

      s
      |> Ecto.Changeset.change(
        until: Enum.max([s.until || until, until], Date),
        given: s.given or until == Date.end_of_month(month),
        refused: if(answer.whole?, do: answer.refused, else: answer.refused || s.refused),
        own: length(answer.own),
        behind: Enum.uniq(s.behind ++ behind(answer.days, settled)),
        error: nil,
        drafted: false
      )
      |> Repo.update!()
    end)
    |> then(&with {:ok, _} <- &1, do: :ok)
  end

  defp behind(days, settled),
    do: for(d <- days, id = settled[d.tenant_id], uniq: true, do: id)

  defp insert(cell_id, days, on_conflict) do
    Repo.insert_all(Day, Enum.map(days, &Map.put(&1, :cell_id, cell_id)),
      on_conflict: on_conflict,
      conflict_target: [:tenant_id, :day]
    )
  end

  # The companies of a month that another cell gave whole, with that one.
  defp settled(cell_id, month) do
    Repo.all(
      from d in in_month(month),
        join: s in __MODULE__,
        on: s.cell_id == d.cell_id and s.month == ^month and s.given,
        where: d.cell_id != ^cell_id,
        distinct: true,
        select: {d.tenant_id, d.cell_id}
    )
    |> Map.new()
  end

  defp few_enough(cell_id, month) do
    of_cell = from d in in_month(month), where: d.cell_id == ^cell_id

    if companies(of_cell) > @most_companies,
      do: Repo.rollback("it gives more than #{@most_companies} companies in a month")
  end

  defp companies(days), do: Repo.one(from d in days, select: count(d.tenant_id, :distinct))

  defp in_month(month),
    do: from(d in Day, where: d.day >= ^month and d.day <= ^Date.end_of_month(month))

  defp of(cell_id, month),
    do: from(s in __MODULE__, where: s.cell_id == ^cell_id and s.month == ^month)

  @doc "Companies on statements of a month that the cell approved itself: not billed here for what is in that cell."
  @spec approved(String.t(), [%{month: Date.t(), tenant_id: String.t()}]) :: :ok
  def approved(cell_id, approved) do
    for {month, ids} <- Enum.group_by(approved, & &1.month, & &1.tenant_id) do
      days =
        from d in in_month(month),
          where: d.cell_id == ^cell_id and not d.billed and d.tenant_id in ^ids

      {n, _} = Repo.update_all(days, set: [billed: true])
      if n > 0, do: Repo.update_all(of(cell_id, month), set: [drafted: false])
    end

    :ok
  end

  @doc """
  The discounts of the cell's companies without a reseller, in place of what it said before. `moved`, the companies that came or
  left: the cell each is in now, and the others; that one says it for its days in them too.
  """
  @spec discounts(String.t(), [%{tenant_id: String.t(), percent: Decimal.t()}], %{
          String.t() => {String.t(), [String.t()]}
        }) :: :ok
  def discounts(cell_id, discounts, moved \\ %{}) do
    left = for {id, {now, _}} <- moved, now != cell_id, do: id
    before = for {id, {^cell_id, others}} <- moved, other <- others, do: {id, other}
    others = Enum.group_by(before, &elem(&1, 0), &elem(&1, 1))

    rows =
      for d <- discounts,
          d.tenant_id not in left,
          id <- [cell_id | Map.get(others, d.tenant_id, [])],
          do: Map.put(d, :cell_id, id)

    {:ok, _} =
      Repo.transaction(fn ->
        Repo.delete_all(
          from d in CellDiscount, where: d.cell_id == ^cell_id and d.tenant_id not in ^left
        )

        for {id, other} <- before,
            do:
              Repo.delete_all(
                from d in CellDiscount, where: d.cell_id == ^other and d.tenant_id == ^id
              )

        for batch <- Enum.chunk_every(rows, @batch), do: Repo.insert_all(CellDiscount, batch)
      end)

    :ok
  end

  @doc "Why the cell gave nothing."
  @spec failed(String.t(), String.t()) :: :ok
  def failed(cell_id, text) do
    Repo.update_all(waiting(cell_id), set: [error: text])
    :ok
  end

  @doc "The cell was removed, in the caller's transaction: what it did not give all of is its own to bill, and nothing waits for it."
  @spec gone(String.t()) :: :ok
  def gone(cell_id) do
    Repo.delete_all(from s in undecided(), where: s.cell_id == ^cell_id)
    Repo.update_all(unfinished(cell_id), set: [elsewhere: true])
    Repo.update_all(from(s in __MODULE__, where: s.cell_id == ^cell_id), set: [refused: nil])
    :ok
  end

  @doc "The cells companies' days came from, by company; nil: the directory itself."
  @spec cells_of([String.t()]) :: %{String.t() => [String.t() | nil]}
  def cells_of(tenant_ids) do
    from(d in Day,
      where: d.tenant_id in ^tenant_ids,
      distinct: true,
      select: {d.tenant_id, d.cell_id}
    )
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  @doc "Ids of the plans that can be billed here."
  @spec plans() :: [String.t()]
  def plans, do: Enum.map(Core.list_plans(), & &1.id)

  @doc "The percentages off companies without a reseller, by `{cell_id, tenant_id}`."
  @spec percents() :: %{{String.t(), String.t()} => Decimal.t()}
  def percents,
    do: Map.new(Repo.all(from d in CellDiscount, select: {{d.cell_id, d.tenant_id}, d.percent}))

  ## A month

  @doc "The cells of a month, by name."
  @spec of_month(Date.t()) :: [t()]
  def of_month(month),
    do: Repo.all(from s in __MODULE__, where: s.month == ^month, order_by: s.cell)

  @doc "Whether the month waits for it."
  @spec held?(t()) :: boolean()
  def held?(s), do: not s.elsewhere and not s.claimed and (not s.given or s.refused != nil)

  @doc "The days a month is worked out from."
  @spec days(Date.t()) :: Ecto.Query.t()
  def days(month) do
    given = from s in __MODULE__, where: s.month == ^month and s.given, select: s.cell_id

    from d in in_month(month),
      where: not d.billed,
      where: is_nil(d.cell_id) or d.cell_id in subquery(given),
      order_by: d.day
  end

  @doc "The month is about to be worked out, in the caller's transaction: what a cell gives from here on is new."
  @spec drafted(Date.t()) :: term()
  def drafted(month) do
    Repo.update_all(from(s in __MODULE__, where: s.month == ^month and (s.given or s.elsewhere)),
      set: [drafted: true]
    )
  end

  @doc "Months with something new in them and nothing to wait for."
  @spec due() :: [Date.t()]
  def due do
    from(s in __MODULE__,
      group_by: s.month,
      having: fragment("bool_or(NOT ?)", s.drafted),
      having:
        fragment(
          "bool_and(? OR ? OR (? AND ? IS NULL))",
          s.claimed,
          s.elsewhere,
          s.given,
          s.refused
        ),
      order_by: s.month,
      select: s.month
    )
    |> Repo.all()
  end
end
