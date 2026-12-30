defmodule QPBX.Notify.Alerts.Told do
  @moduledoc """
  At which severity people were told of an alert, and when (`told_at`: Unix seconds by severity). It may fall and rise again:
  who was told at the worst hears that it is over, and a rise is told again only after `alert_repeat_minutes`.
  """
  alias QPBX.Core
  alias QPBX.Notify.Alerts.Alert
  alias QPBX.Notify.Catalogue

  # Seconds a critical one waits to be told again.
  @critical_hold 300

  @doc "Seconds until an alert that was over and came back is told again at this severity."
  @spec hold(String.t()) :: pos_integer()
  def hold(severity) do
    repeat = Core.platform_limits().alert_repeat_minutes * 60
    if severity == "critical", do: min(repeat, @critical_hold), else: repeat
  end

  @doc "`told_at` once it is told now at `severity`."
  @spec now(Alert.t() | nil, String.t()) :: map()
  def now(alert, severity),
    do: Map.put(if(alert, do: alert.told_at, else: %{}), severity, System.os_time(:second))

  @doc """
  Whether a rise to this severity is no news: told at it or worse within `alert_repeat_minutes`, or, of an acknowledged one,
  acknowledged as such.
  """
  @spec already?(Alert.t(), String.t()) :: boolean()
  def already?(%{state: "acknowledged", acknowledged_as: as}, severity),
    do: Catalogue.at_least?(as, severity)

  def already?(alert, severity) do
    recent = System.os_time(:second) - Core.platform_limits().alert_repeat_minutes * 60

    Enum.any?(alert.told_at, fn {told, at} ->
      Catalogue.at_least?(told, severity) and at > recent
    end)
  end

  @doc "The worst severity it was told at."
  @spec worst(Alert.t()) :: String.t()
  def worst(alert),
    do: Enum.find(~w(critical warning info), alert.severity, &is_map_key(alert.told_at, &1))

  @doc "The severity it was told at last."
  @spec last(Alert.t()) :: String.t()
  def last(%{told_at: told} = alert) when told == %{}, do: alert.severity

  def last(%{told_at: told}) do
    latest = told |> Map.values() |> Enum.max()
    Enum.find(~w(critical warning info), &(told[&1] == latest))
  end
end
