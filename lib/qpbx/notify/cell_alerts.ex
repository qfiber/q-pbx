defmodule QPBX.Notify.CellAlerts do
  @moduledoc """
  The alerts of a directory's cells about their machines (#9, G-7): those of no company that platform admins are told of. In a
  cell `told/0` is what its heartbeat says of them; on the directory `Follow` raises them as its own, named with the cell, and
  resolves what is over there, of a removed cell too. A cell nobody hears of is an alert of its own (`cell_silent`).

  What a cell does not tell in full, or was too much to raise, is counted in one more alert (`cell_more`).

  A cell is not trusted to be calm: one that comes back is shown as open at once, but told again only `alert_repeat_minutes`
  after the last time (a critical one 5 minutes). In an hour 20 of a cell are told, and 60 critical ones; alerts of a lower
  severity never count. Its emails count the same way, by themselves (`QPBX.Notify.Alerts.Delivery`).
  """
  import Ecto.Query
  alias QPBX.Notify.Alerts.Alert
  alias QPBX.Notify.{AlertText, Catalogue}
  alias QPBX.Repo

  @kinds ~w(cell_alert cell_notice)
  @all ["cell_silent", "cell_more" | @kinds]
  # Of one cell: told at once in full, and raised in an hour.
  @most 20
  # A real outage has 20 critical ones at once at most (`@most`): each raised, resolved and raised again.
  @most_critical 60
  # Open in a cell, by id.
  @most_open 2_000
  @day 86_400
  # Over within a heartbeat: told once more, so that it is not missed.
  @just_over 180

  @spec most() :: pos_integer()
  def most, do: @most

  @doc "How many of a cell are told in an hour, those as severe counted."
  @spec most(String.t()) :: pos_integer()
  def most("critical"), do: @most_critical
  def most(_severity), do: @most

  @spec most_open() :: pos_integer()
  def most_open, do: @most_open

  @doc "Whether it is a cell's, on the directory: acknowledged and resolved in the cell."
  @spec of_cell?(struct()) :: boolean()
  def of_cell?(%{kind: kind}), do: kind in of_cells()

  @doc "The kinds a directory has about its cells."
  @spec about_cells() :: [String.t()]
  def about_cells, do: @all

  @doc "In a cell: whether it is one the directory tells of."
  @spec own?(struct()) :: boolean()
  def own?(alert), do: alert.tenant_id == nil and alert.kind in kinds()

  @doc "The kinds of those."
  @spec of_cells() :: [String.t()]
  def of_cells, do: ["cell_more" | @kinds]

  @doc "In a cell: whether `told/0` has it."
  @spec told?(struct()) :: boolean()
  def told?(alert), do: own?(alert) and alert.id in Repo.all(from a in listed(), select: a.id)

  @doc "In a cell: the kinds `told/0` tells."
  @spec kinds() :: [String.t()]
  def kinds, do: Catalogue.for_platform_admins() -- ["test" | @all]

  @doc """
  In a cell: its alerts of no company, one of a key, the most serious first and of those the open ones; those just over and the
  notices of the last day too (`open` false), 20 at most. `count` grows only while people hear of repeats.
  """
  @spec told() :: [map()]
  def told, do: listed() |> Repo.all() |> Enum.map(&said/1)

  @doc "In a cell: the ids of all its open alerts of no company, 2,000 at most."
  @spec open() :: [String.t()]
  def open do
    Repo.all(
      from a in Alert,
        where: is_nil(a.tenant_id) and a.kind in ^kinds() and a.state != "resolved",
        order_by: [desc: a.inserted_at],
        limit: @most_open,
        select: a.id
    )
  end

  defp listed do
    {notices, problems} = Enum.split_with(kinds(), &Catalogue.notice?/1)
    now = DateTime.utc_now()
    day = DateTime.add(now, -@day)
    just = DateTime.add(now, -@just_over)

    last =
      from a in Alert,
        where: is_nil(a.tenant_id),
        where:
          (a.kind in ^problems and (a.state != "resolved" or a.resolved_at > ^just)) or
            (a.kind in ^notices and a.inserted_at > ^day),
        distinct: a.key,
        order_by: [a.state == "resolved", desc: a.inserted_at]

    from a in subquery(last),
      order_by: [
        fragment("array_position(ARRAY['critical', 'warning', 'info'], ?::text)", a.severity),
        a.state == "resolved",
        desc: a.inserted_at
      ],
      limit: @most
  end

  defp said(a) do
    %{
      id: a.id,
      key: a.key,
      kind: a.kind,
      category: a.category,
      severity: a.severity,
      open: a.state != "resolved",
      notice: Catalogue.notice?(a.kind),
      count: if(a.state == "open" and not Catalogue.condition?(a.kind), do: a.count, else: 1),
      raised_at: a.inserted_at,
      texts: AlertText.texts(a)
    }
  end

  ## On the directory

  @doc "Deletes those over for 90 days, with what was sent of them: `QPBX.Notify.CellAlerts.Prune`, nightly."
  @spec prune() :: non_neg_integer()
  def prune do
    old = DateTime.add(DateTime.utc_now(), -90 * @day)

    {n, _} =
      Repo.delete_all(
        from a in Alert,
          where: a.kind in ^@all and a.state == "resolved" and a.resolved_at < ^old
      )

    n
  end
end
