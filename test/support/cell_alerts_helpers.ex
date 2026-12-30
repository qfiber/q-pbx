defmodule QPBX.CellAlertsHelpers do
  @moduledoc "On a directory: a cell that tells its alerts, and what became of them (`QPBX.Notify.CellAlerts`)."
  use Boundary, top_level?: true, check: [in: false, out: false]
  import Ecto.Query, only: [from: 2]
  alias QPBX.{Directory, Repo}
  alias QPBX.Directory.{Cell, Watch}
  alias QPBX.Notify.Alerts
  alias QPBX.Notify.Alerts.{Alert, Notification}

  @actor {:system, "t"}

  def cell(name) do
    {:ok, cell, _} = Directory.invite_cell(%{name: name, address: "https://#{name}.test"}, @actor)
    now = DateTime.utc_now(:second)

    cell
    |> Ecto.Changeset.change(fingerprint: name, joined_at: now, last_seen_at: now)
    |> Repo.update!()
  end

  def said(key, more \\ %{}) do
    %{
      "id" => Ecto.UUID.generate(),
      "key" => key,
      "kind" => "disk",
      "category" => "health",
      "severity" => "warning",
      "open" => true,
      "notice" => false,
      "count" => 1,
      "raised_at" => "2026-12-30T08:00:00Z",
      "texts" => %{"en" => ["Disk space low", "93% used"], "ar" => ["مساحة القرص", "93%"]}
    }
    |> Map.merge(more)
  end

  # What the cell says, then a look of the directory's.
  def told(cell, alerts, open \\ nil) do
    :ok = Directory.cell_alerts(cell, alerts, open)
    look()
  end

  def look, do: Watch.look({ago(3600), ago(30)}, DateTime.utc_now())
  def ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds)

  def alerts, do: Repo.all(from a in Alert, order_by: a.inserted_at)
  def states, do: Enum.map(alerts(), &{&1.key |> String.split(":") |> List.last(), &1.state})

  def notices(channel, account \\ nil) do
    q = from n in Notification, where: n.channel == ^channel, order_by: n.inserted_at
    q = if account, do: from(n in q, where: n.account_id == ^account.id), else: q
    Repo.all(q)
  end

  # So long ago, all of them.
  def earlier(minutes) do
    for a <- alerts() do
      back = &(&1 && DateTime.add(&1, -minutes * 60))

      times =
        Map.new(~w(inserted_at updated_at notified_at resolved_at)a, &{&1, back.(Map.get(a, &1))})

      times =
        Map.put(times, :told_at, Map.new(a.told_at, fn {s, at} -> {s, at - minutes * 60} end))

      told = for at <- a.data["told"] || [], do: at - minutes * 60
      times = if told == [], do: times, else: Map.put(times, :data, %{a.data | "told" => told})
      a |> Ecto.Changeset.change(times) |> Repo.update!()
    end
  end

  def silent_for(cell, seconds) do
    at = seconds |> ago() |> DateTime.truncate(:second)
    seen = [joined_at: at, last_seen_at: at]
    Repo.update_all(from(c in Cell, where: c.id == ^cell.id), set: seen)
  end

  @doc "Raises one of this installation."
  def raise_here(kind, key, more \\ %{}) do
    {:ok, alert} =
      %{kind: kind, key: key, title: "T #{key}", message: "M"}
      |> Map.merge(more)
      |> Alerts.raise()

    alert
  end

  @doc "An admin copied from the directory."
  def copied do
    QPBX.Fixtures.platform_admin_fixture()
    |> Ecto.Changeset.change(from_directory: true)
    |> Repo.update!()
  end
end
