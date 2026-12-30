defmodule QPBX.Directory.Watch do
  @moduledoc """
  On the directory (its leader): twice a minute the alerts of its joined cells, what each said last with its heartbeat, and a cell not
  heard of for `directory_silent_minutes` (`Core.PlatformLimits`), are made the directory's own (`QPBX.Notify.follow_cells/1`).
  While this did not run, or the database was away, no heartbeat could be noted: the minutes count from then.
  """
  use GenServer
  import Ecto.Query
  require Logger
  alias QPBX.{Core, Directory, Notify, Repo}
  alias QPBX.Directory.{Cell, Cells}
  alias QPBX.Notify.Catalogue

  @every 30_000
  # Seconds since the last look that went well.
  @away 90

  def start_link(_),
    do: if(Directory.enabled?(), do: GenServer.start_link(__MODULE__, nil), else: :ignore)

  @impl true
  def init(nil) do
    Process.send_after(self(), :look, @every)
    now = DateTime.utc_now()
    {:ok, {now, now}}
  end

  @impl true
  def handle_info(:look, watch) do
    Process.send_after(self(), :look, @every)
    {:noreply, look(watch, DateTime.utc_now())}
  end

  @doc false
  # `{since, last}`: watching since then, and the last look that went well.
  def look({since, last} = watch, now) do
    since = if DateTime.diff(now, last) > @away, do: now, else: since
    since |> cells(now) |> Notify.follow_cells()
    {since, now}
  catch
    kind, reason ->
      Logger.error("directory: cells' alerts: #{Exception.format_banner(kind, reason)}")
      watch
  end

  defp cells(since, now) do
    minutes = Core.platform_limits().directory_silent_minutes
    joined = from c in Cell, where: not is_nil(c.joined_at) and is_nil(c.removed_at)

    said = select_merge(joined, [c], %{alerts: c.alerts, open_alerts: c.open_alerts})

    for c <- Repo.all(said) do
      heard = Enum.max([c.joined_at, c.last_seen_at || c.joined_at], DateTime)

      silent =
        if DateTime.diff(now, Enum.max([since, heard], DateTime)) >= minutes * 60, do: minutes

      open = c.open_alerts || []
      %{id: c.id, name: c.name, silent: silent, heard: heard, alerts: c.alerts, open: open}
    end
  end

  @doc """
  Keeps the alerts a cell's heartbeat tells (`QPBX.Notify.alerts_for_directory/0`): the first of the right shape, their texts cut, on one line and
  without links; `open`, the ids of all that are open there. Without a list, from a cell of an older release, what is open there
  is unknown: what it said last stays.
  """
  @spec told(Cell.t(), term(), term()) :: :ok | {:error, :busy | :unknown_cell}
  def told(cell, alerts, open \\ nil)

  def told(cell, alerts, open) when is_list(alerts) do
    alerts = alerts |> Enum.take(Notify.most_cell_alerts()) |> Enum.flat_map(&read/1)
    said = [alerts: Enum.uniq_by(alerts, & &1["key"]), open_alerts: ids(open)]

    Cells.alone(cell, fn cell ->
      kept = from c in Cell, where: c.id == ^cell.id, select: [c.alerts, c.open_alerts]

      if Repo.one(kept) != Keyword.values(said),
        do: Repo.update_all(from(c in Cell, where: c.id == ^cell.id), set: said)

      :ok
    end)
  end

  def told(_cell, _alerts, _open), do: :ok

  defp ids(open) when is_list(open) do
    open = Enum.take(open, Notify.most_open_cell_alerts())
    for id <- open, {:ok, id} <- [Ecto.UUID.cast(id)], uniq: true, do: id
  end

  defp ids(_), do: nil

  defp read(%{"key" => key, "kind" => kind, "count" => count} = a)
       when is_binary(key) and is_binary(kind) and is_integer(count) and count > 0 do
    with {:ok, id} <- Ecto.UUID.cast(a["id"]),
         true <- is_boolean(a["open"]) and is_boolean(a["notice"]),
         true <- a["severity"] in Catalogue.severities(),
         %{} = texts <- Cells.texts(a["texts"]) do
      [
        %{
          "id" => id,
          "key" => Cells.line(key, 150),
          "kind" => Cells.line(kind, 50),
          # One of a newer release.
          "category" => if(a["category"] in Catalogue.categories(), do: a["category"]),
          "severity" => a["severity"],
          "open" => a["open"] and not a["notice"],
          "notice" => a["notice"],
          "count" => min(count, 1_000_000),
          "raised_at" => Cells.line(a["raised_at"], 40),
          "texts" => texts
        }
      ]
    else
      _ -> []
    end
  end

  defp read(_), do: []
end
