defmodule QPBX.Billing.Handover do
  @moduledoc """
  In a cell of a directory: the months the directory bills, from the one the cell joined in to the one before it left in,
  the companies it bills itself all the same, and the days it gives the directory for them (`docs/BILLING.md`, Over several cells).
  """
  use Ecto.Schema
  import Ecto.Query
  alias QPBX.Billing.{Day, Discount, Statement}
  alias QPBX.Repo

  # As `QPBX.Directory.Answer` takes at most.
  @most_rows 10_000
  @most_days 7

  # A row for each stay in a directory.
  schema "billing_handover" do
    # SHA-256 of its authority's certificate: another directory at the same address never billed what this one did.
    field :directory, :binary
    # First days of months; `until`: the first one billed here again.
    field :since, :date
    field :until, :date
  end

  @doc "Joined, in the caller's transaction: from this month on the directory bills."
  @spec joined(binary(), Date.t()) :: :ok
  def joined(authority, today \\ Date.utc_today()) do
    left(today)
    directory = :crypto.hash(:sha256, authority)
    month = Date.beginning_of_month(today)
    last = Repo.one(from h in __MODULE__, order_by: [desc: h.id], limit: 1)

    # Left and back within a month: that month was never billed here.
    if last && last.directory == directory && last.until == month,
      do: last |> Ecto.Changeset.change(until: nil) |> Repo.update!(),
      else: Repo.insert!(%__MODULE__{directory: directory, since: month})

    :ok
  end

  @doc "Left, in the caller's transaction: this month is billed here."
  @spec left(Date.t()) :: :ok
  def left(today \\ Date.utc_today()) do
    month = Date.beginning_of_month(today)
    Repo.update_all(from(h in __MODULE__, where: is_nil(h.until)), set: [until: month])
    :ok
  end

  @doc """
  The directory does not bill the months before this one: those of this stay are billed here after all, when an admin
  confirms it (`:left` in `whose/1`).
  """
  @spec own_before(Date.t(), Date.t()) :: :ok
  def own_before(month, today \\ Date.utc_today()) do
    month = [month, today] |> Enum.min(Date) |> Date.beginning_of_month()

    Repo.transaction(fn ->
      stay =
        Repo.one(
          from h in __MODULE__, where: is_nil(h.until) and h.since < ^month, lock: "FOR UPDATE"
        )

      if stay do
        stay |> Ecto.Changeset.change(until: month) |> Repo.update!()
        Repo.insert!(%__MODULE__{directory: stay.directory, since: month})
      end
    end)

    :ok
  end

  @doc """
  Whose a month is: `:directory`, `:left` (one the cell has left billed it, or should have) or nil: billed here. A
  directory's month but for the companies of `own/1`.
  """
  @spec whose(Date.t()) :: :directory | :left | nil
  def whose(month) do
    stays = from h in __MODULE__, where: h.since <= ^month, select: h.until

    case Repo.all(from h in stays, where: is_nil(h.until) or h.until > ^month) do
      [] -> nil
      stays -> if nil in stays, do: :directory, else: :left
    end
  end

  @doc "The first month the directory bills, nil: in none."
  @spec since() :: Date.t() | nil
  def since, do: Repo.one(from h in __MODULE__, where: is_nil(h.until), select: h.since)

  @doc """
  Ids of the companies this cell bills itself for the whole of a month, also in a directory: on any day of it on a plan
  or under a reseller of its own. Kept with each day, so the same whenever it is asked.
  """
  @spec own(Date.t()) :: Ecto.Query.t()
  def own(month) do
    from d in Day,
      where: is_nil(d.cell_id) and d.day >= ^month and d.day <= ^Date.end_of_month(month),
      group_by: d.tenant_id,
      having: fragment("bool_or(?)", d.own),
      select: d.tenant_id
  end

  @doc """
  What the directory asks for: the days `from`..`to`, of one month, of the companies on a plan that it bills, whole days
  only and at most a week or `most` rows, the last one `through`; never a day whose calls may still be counted. The
  companies the cell bills itself in that month (`own`), those on its own approved statements of that month and of last
  month on, and the discounts of those without a reseller, as they are now.
  """
  @spec answer(Date.t(), Date.t(), Date.t(), pos_integer()) :: map()
  def answer(from, to, today \\ Date.utc_today(), most \\ @most_rows) do
    last = Enum.min([to, Date.add(today, -2), Date.add(from, @most_days - 1)], Date)
    {days, through} = from |> days(last, most) |> whole(last, most)

    %{
      since: since() || Date.beginning_of_month(today),
      through: Enum.max([through, Date.add(from, -1)], Date),
      days: days,
      own: from |> Date.beginning_of_month() |> own_of(most),
      approved: approved(from, today, most),
      discounts: discounts(most)
    }
  end

  defp days(from, last, most) do
    fields = ~w(tenant_id day tenant_name reseller_id plan_id extensions suspended seconds)a

    Repo.all(
      from d in Day,
        where: is_nil(d.cell_id) and d.day >= ^from and d.day <= ^last,
        where: not is_nil(d.plan_id),
        where: d.tenant_id not in subquery(from |> Date.beginning_of_month() |> own()),
        order_by: d.day,
        limit: ^(most + 1),
        select: map(d, ^fields)
    )
  end

  defp whole(days, last, most) when length(days) <= most, do: {days, last}

  defp whole(days, _last, _most) do
    %{day: cut} = List.last(days)
    {Enum.reject(days, &(&1.day == cut)), Date.add(cut, -1)}
  end

  # First those the directory may have days of, from before the change.
  defp own_of(month, most),
    do: Repo.all(from d in own(month), order_by: fragment("bool_and(?)", d.own), limit: ^most)

  defp approved(from, today, most) do
    last_month = today |> Date.beginning_of_month() |> Date.shift(month: -1)
    since = Enum.min([Date.beginning_of_month(from), last_month], Date)

    billed =
      Repo.all(
        from s in Statement,
          where: s.status == "approved" and s.month >= ^since,
          select:
            {s.month,
             type(
               fragment("ARRAY(SELECT x->>'tenant_id' FROM unnest(?) x)", s.sections),
               {:array, Ecto.UUID}
             )}
      )

    for {month, companies} <- Enum.group_by(billed, &elem(&1, 0), &elem(&1, 1)),
        # The directory never has days of those.
        own = month |> own() |> Repo.all() |> MapSet.new(),
        id <- List.flatten(companies),
        id not in own do
      %{month: month, tenant_id: id}
    end
    |> Enum.take(most)
  end

  defp discounts(most) do
    discounts =
      from d in Discount,
        where: not is_nil(d.tenant_id),
        order_by: d.tenant_id,
        limit: ^most,
        select: {d.tenant_id, d.percent}

    for {id, percent} <- Repo.all(discounts),
        do: %{
          tenant_id: id,
          percent: percent |> Decimal.normalize() |> Decimal.to_string(:normal)
        }
  end
end
