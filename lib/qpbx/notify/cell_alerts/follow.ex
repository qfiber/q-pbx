defmodule QPBX.Notify.CellAlerts.Follow do
  @moduledoc "On a directory: its cells' alerts become its own (`QPBX.Notify.CellAlerts`)."
  use Gettext, backend: QPBX.Notify.Gettext
  import Ecto.Query
  require Logger
  alias QPBX.Notify.{Alerts, AlertText, Catalogue, CellAlerts}
  alias QPBX.Notify.Alerts.{Alert, Told}
  alias QPBX.Repo

  @kinds ~w(cell_alert cell_notice)
  @hour 3_600
  @day 86_400
  # Open here of one cell, those as severe counted.
  @most_rows 200

  @type cell :: %{
          id: String.t(),
          name: String.t(),
          silent: pos_integer() | nil,
          heard: DateTime.t(),
          alerts: [map()],
          open: [String.t()]
        }

  @doc """
  Raises and resolves until the open alerts here are those of these `cells`, all that are joined: `silent`, the minutes after
  which a cell not heard of is one, or nil; `heard`, when it last was; `alerts` and `open`, what it said last (`told/0`,
  `open/0`), checked by the caller. Runs in one process.
  """
  @spec follow([cell()]) :: :ok
  def follow(cells) do
    rows = rows()
    for cell <- cells, do: safely(cell, fn -> tell_all(items(cell), cell, rows) end)

    rows = rows()

    more =
      for cell <- cells, item <- List.wrap(safely(cell, fn -> more(cell, rows) end)), do: item

    for cell <- cells,
        do:
          safely(cell, fn -> tell_all(Enum.filter(more, &(&1.cell == cell.name)), cell, rows) end)

    cells = Map.new(cells, &{&1.name, &1})
    more = Enum.map(more, & &1.key)
    rows = Enum.filter(rows, &open?/1)
    for row <- rows, not open_there?(row, cells[row.data["cell"]], more), do: over(row)
    rows |> Enum.filter(&named?(&1, cells[&1.data["cell"]])) |> named()

    :ok
  end

  defp safely(cell, fun) do
    fun.()
  rescue
    e ->
      Logger.error("alerts of cell #{cell.name}: #{Exception.message(e)}")
      nil
  end

  # The open ones and those over in the last two days, the newest first.
  defp rows do
    since = DateTime.add(DateTime.utc_now(), -2 * @day)

    Repo.all(
      from a in Alert,
        where: is_nil(a.tenant_id) and a.kind in ^CellAlerts.about_cells(),
        where: a.state != "resolved" or a.resolved_at > ^since,
        order_by: [desc: a.inserted_at]
    )
  end

  defp items(cell) do
    told = for a <- cell.alerts, do: item(cell, a)
    if cell.silent, do: [silent(cell) | told], else: told
  end

  defp item(cell, a) do
    %{
      cell: cell.name,
      key: "cell:#{cell.id}:#{a["key"]}",
      kind: if(a["notice"], do: "cell_notice", else: "cell_alert"),
      id: a["id"],
      open: a["open"],
      category: a["category"],
      severity: a["severity"],
      count: a["count"],
      data: Map.take(a, ~w(kind raised_at)),
      words: &AlertText.put_texts(&1, a["texts"], cell.name)
    }
  end

  defp silent(cell) do
    title = {dgettext_noop("alerts", "Cell not heard of: %{cell}"), %{cell: cell.name}}

    message =
      {dgettext_noop(
         "alerts",
         "The cell %{cell} has not been heard of for %{minutes} minutes. Its calls may go on. Check its servers and its connection to the directory; until it is back, its other alerts do not arrive here."
       ), %{cell: cell.name, minutes: cell.silent}}

    about(cell, "cell_silent", "critical", title, message)
  end

  # What is open there and not here: not told in full, or too much for an hour.
  defp more(cell, rows) do
    shown = for row <- rows, open?(row), row.data["cell"] == cell.name, do: row.data["id"]

    case length(cell.open -- shown) do
      0 ->
        nil

      n ->
        title = {dgettext_noop("alerts", "More open alerts in cell %{cell}"), %{cell: cell.name}}

        message =
          {dgettext_noop(
             "alerts",
             "%{count} more alerts are open in the cell %{cell} than are shown here. Open the cell to see them all."
           ), %{cell: cell.name, count: n}}

        about(cell, "cell_more", worst(cell, shown), title, message)
    end
  end

  # Of those told in full but not shown, and of the rest.
  defp worst(cell, shown) do
    unlisted = (cell.open -- shown) -- Enum.map(cell.alerts, & &1["id"])
    rest = if unlisted == [], do: [], else: [rest(cell.alerts)]
    missing = for a <- cell.alerts, a["open"], a["id"] not in shown, do: a["severity"]
    Enum.find(~w(critical warning), "info", &(&1 in (rest ++ missing)))
  end

  # The worst that those not told in full can be: anything when some of the list could not be read, else no worse than
  # its last, and less than that when it is over, for open ones come first.
  defp rest(alerts) do
    case {length(alerts) < CellAlerts.most(), List.last(alerts)} do
      {true, _} -> "critical"
      {_, %{"open" => true, "severity" => severity}} -> severity
      {_, %{"severity" => "critical"}} -> "warning"
      _ -> "info"
    end
  end

  defp about(cell, kind, severity, title, message) do
    %{
      cell: cell.name,
      key: kind <> ":" <> cell.id,
      kind: kind,
      id: cell.id,
      open: true,
      category: nil,
      severity: severity,
      count: 1,
      data: %{},
      words: &AlertText.put(&1, title, message)
    }
  end

  defp tell_all(items, cell, rows) do
    hour_ago = System.os_time(:second) - @hour

    told =
      for row <- rows,
          row.kind in @kinds and row.data["cell"] == cell.name,
          at <- row.data["told"] || [],
          at > hour_ago,
          do: Told.worst(row)

    items
    |> fitting(cell, rows)
    |> Enum.reduce(told, fn item, told ->
      row = Enum.find(rows, &(&1.key == item.key))
      if tell(item, row, room?(item, told)) == :told, do: [item.severity | told], else: told
    end)
  end

  # Without the new ones that are more than may be open here: only those as severe count.
  defp fitting(items, cell, rows) do
    open = for r <- rows, open?(r), r.kind in @kinds, r.data["cell"] == cell.name, do: r
    keys = Enum.map(open, & &1.key)

    {fit, _} =
      Enum.flat_map_reduce(items, Enum.map(open, &severest/1), fn item, severities ->
        cond do
          item.kind not in @kinds or item.key in keys ->
            {[item], severities}

          as_severe(severities, item.severity) < @most_rows ->
            {[item], [item.severity | severities]}

          true ->
            {[], severities}
        end
      end)

    fit
  end

  # As told, or as it waits to be told.
  defp severest(row) do
    told = Told.worst(row)
    if Catalogue.at_least?(told, row.severity), do: told, else: row.severity
  end

  # Whether one more of this severity may be told this hour: only those as severe count.
  defp room?(%{kind: kind}, _told) when kind not in @kinds, do: true

  defp room?(%{severity: severity}, told) do
    as_severe(told, severity) < CellAlerts.most(severity)
  end

  defp as_severe(severities, least), do: Enum.count(severities, &Catalogue.at_least?(&1, least))

  # `:told` when people hear of it now, as of a new one.
  defp tell(item, nil, room?), do: if(room?, do: raise_new(item))

  defp tell(item, %{state: "resolved"} = row, room?) do
    cond do
      # A notice, or one that was over before it was told, is told once.
      not item.open and row.data["id"] == item.id -> nil
      room? and due?(item, row) -> raise_new(item)
      item.open -> put(row, item, waiting: true)
      true -> nil
    end
  end

  defp tell(item, row, room?) do
    waiting? = row.data["waiting"] == true
    times = again(item, row)

    cond do
      item.open and room? and news?(item, row, waiting?) ->
        tell_again(row, item)

      waiting? or times <= 0 ->
        if item.open, do: put(row, item, waiting: waiting?)

      true ->
        attrs = Map.merge(attrs(item, row.data["told"]), %{severity: row.severity, times: times})
        {:ok, _} = Alerts.raise(attrs)
    end
  end

  # Back for long enough, or worse than it was.
  defp news?(item, row, true), do: due?(item, row)
  defp news?(item, row, false), do: not Catalogue.at_least?(row.severity, item.severity)

  defp due?(item, row) do
    DateTime.diff(DateTime.utc_now(), row.notified_at) >= Told.hold(item.severity)
  end

  # How often it happened since: over and back between two heartbeats is once.
  defp again(item, row) do
    cond do
      row.data["id"] == item.id -> item.count - row.data["count"]
      item.open -> 1
      true -> 0
    end
  end

  defp attrs(item, told) do
    data =
      Map.merge(item.data, %{
        "cell" => item.cell,
        "id" => item.id,
        "count" => item.count,
        "told" => told || []
      })

    item |> Map.take(~w(key kind category severity)a) |> Map.put(:data, data) |> item.words.()
  end

  defp raise_new(item) do
    {:ok, _} = item |> attrs([System.os_time(:second)]) |> Alerts.raise()
    :told
  end

  defp tell_again(row, item) do
    now = DateTime.utc_now()

    told =
      Enum.take([System.os_time(:second) | row.data["told"] || []], CellAlerts.most("critical"))

    %{title: title, message: message, data: data} = attrs(item, told)

    {:ok, _} =
      Alerts.tell_raised(from(a in Alert, where: a.id == ^row.id, select: a),
        set: [
          severity: item.severity,
          title: title,
          message: message,
          data: data,
          count: row.count + 1,
          repeats: 0,
          notified_at: now,
          updated_at: now,
          told_at: Told.now(row, item.severity)
        ]
      )

    :told
  end

  # Shown as it is now, without telling anyone.
  defp put(row, item, waiting: waiting?) do
    %{title: title, message: message, data: data} = attrs(item, row.data["told"])

    severity = if waiting?, do: item.severity, else: row.severity
    shown = {"open", row.message, row.severity, row.data["id"]}

    if {row.state, message, severity, item.id} != shown do
      # The count told of stays, for `again/2`.
      data = Map.merge(data, %{"waiting" => waiting?, "count" => row.data["count"]})
      now = [state: "open", resolved_at: nil, severity: severity]
      set(row, now ++ [title: title, message: message, data: data])
    end

    nil
  end

  defp set(row, fields) do
    fields = [updated_at: DateTime.utc_now()] ++ fields
    {1, [row]} = Repo.update_all(from(a in Alert, where: a.id == ^row.id, select: a), set: fields)
    row
  end

  defp open?(row), do: row.state != "resolved"

  # Removed.
  defp open_there?(_row, nil, _more), do: false

  # The directory's own restart is no sign of life.
  defp open_there?(%{kind: "cell_silent"} = row, cell, _more),
    do: cell.silent != nil or not DateTime.after?(cell.heard, row.updated_at)

  defp open_there?(%{kind: "cell_more"} = row, _cell, more), do: row.key in more

  # Of more than it can list, what is not listed is unknown: open for a day more.
  defp open_there?(row, cell, _more) do
    named?(row, cell) or
      (length(cell.open) >= CellAlerts.most_open() and
         DateTime.diff(DateTime.utc_now(), row.updated_at) < @day)
  end

  # Whether the cell says that it is open.
  defp named?(%{kind: kind} = row, %{} = cell) when kind in @kinds do
    row.data["id"] in cell.open or
      Enum.any?(cell.alerts, &(&1["open"] == true and "cell:#{cell.id}:#{&1["key"]}" == row.key))
  end

  defp named?(_row, _cell), do: false

  # `updated_at` says when a cell last named it, to the hour.
  defp named(rows) do
    now = DateTime.utc_now()
    old = for row <- rows, DateTime.diff(now, row.updated_at) > @hour, do: row.id

    if old != [],
      do: Repo.update_all(from(a in Alert, where: a.id in ^old), set: [updated_at: now])
  end

  # Nobody was told that it came back.
  defp over(%{data: %{"waiting" => true}} = row),
    do: set(row, state: "resolved", resolved_at: DateTime.utc_now(:second))

  defp over(row), do: Alerts.resolve(row, "system")
end
