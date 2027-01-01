defmodule QPBX.Billing.Day do
  @moduledoc """
  What a company was on one of its days (its time zone), for the month's charges: its plan,
  extensions, whether it was suspended, and the outside talk time per destination class. Written
  every hour, so a day keeps its last hour's state and a company deleted since keeps its days.
  """
  use Ecto.Schema
  import Ecto.Query
  alias QPBX.{Core, Repo, Telephony}
  alias QPBX.Core.LocalDay

  @primary_key false
  schema "billing_days" do
    field :tenant_id, :binary_id, primary_key: true
    field :day, :date, primary_key: true
    field :tenant_name, :string
    field :reseller_id, :binary_id
    field :reseller_name, :string
    field :plan_id, :binary_id
    field :extensions, :integer
    field :suspended, :boolean
    field :seconds, :map, default: %{}

    # On a plan or under a reseller of this installation's own: in a cell it bills the company's month itself
    # (`QPBX.Billing.Handover`).
    field :own, :boolean, default: false

    # On a directory (`QPBX.Billing.Source`): the cell it came from, nil: here; and whether its cell billed it itself.
    field :cell_id, :binary_id
    field :billed, :boolean, default: false
  end

  @type t :: %__MODULE__{}

  @doc """
  Records every company's today, and its yesterday's talk time (calls that ended past midnight). Not the today of one that
  moved to another cell: that one counts it.
  """
  def record(now \\ DateTime.utc_now()) do
    counts = Core.extension_counts()

    for {tz, tenants} <- Enum.group_by(Core.list_tenants(), & &1.timezone),
        chunk <- Enum.chunk_every(tenants, 1000) do
      today = now |> LocalDay.local(tz) |> DateTime.to_date()
      yesterday = Date.add(today, -1)

      here = Enum.filter(chunk, &is_nil(&1.moved_to))
      save(rows(here, today, tz, counts), {:replace_all_except, [:tenant_id, :day]})

      # Only a yesterday already recorded: a company is not charged for a day before it was seen.
      known =
        Repo.all(
          from d in __MODULE__,
            where: d.day == ^yesterday and d.tenant_id in ^Enum.map(chunk, & &1.id),
            select: d.tenant_id
        )

      chunk
      |> Enum.filter(&(&1.id in known))
      |> rows(yesterday, tz, counts)
      |> save({:replace, [:seconds]})
    end

    :ok
  end

  defp save(rows, on_conflict),
    do:
      Repo.insert_all(__MODULE__, rows,
        on_conflict: on_conflict,
        conflict_target: [:tenant_id, :day]
      )

  defp rows(tenants, day, tz, counts) do
    from = LocalDay.start(day, tz)
    to = day |> Date.add(1) |> LocalDay.start(tz)
    seconds = Telephony.outbound_seconds(Enum.map(tenants, & &1.id), from, to)

    for t <- tenants do
      %{
        tenant_id: t.id,
        day: day,
        tenant_name: t.name,
        reseller_id: t.reseller_id,
        reseller_name: t.reseller && t.reseller.name,
        plan_id: t.plan_id,
        own: own?(t.plan, day) or own?(t.reseller, day),
        extensions: Map.get(counts, t.id, 0),
        # Not for the minutes it is paused to move.
        suspended: Core.suspended?(%{t | moving_at: nil}),
        seconds: Map.get(seconds, t.id, %{})
      }
    end
  end

  defp own?(nil, _day), do: false
  defp own?(%{from_directory: false}, _day), do: true

  # A reseller the directory deleted: its companies' month then is still billed there.
  defp own?(%{directory_removed_at: %DateTime{} = at}, day),
    do: Date.before?(DateTime.to_date(at), Date.beginning_of_month(day))

  defp own?(_, _day), do: false
end
