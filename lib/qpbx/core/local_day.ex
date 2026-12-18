defmodule QPBX.Core.LocalDay do
  @moduledoc """
  When a day starts in a time zone, for filters and totals by the tenant's days; any other local
  time in UTC.
  """

  @doc "`date`'s midnight in time zone `tz`, in UTC."
  @spec start(Date.t(), String.t() | nil) :: DateTime.t()
  def start(date, tz), do: at(date, ~T[00:00:00], tz)

  @doc "When a day typed in a filter (`YYYY-MM-DD`) starts; nil when it is not one."
  @spec first(term, String.t() | nil) :: DateTime.t() | nil
  def first(typed, tz), do: with(%Date{} = d <- date(typed), do: start(d, tz))

  @doc "When the day after one typed in a filter starts; nil when it is not one."
  @spec after_last(term, String.t() | nil) :: DateTime.t() | nil
  def after_last(typed, tz),
    do: with(%Date{} = d <- date(typed), do: d |> Date.add(1) |> start(tz))

  defp date(typed) when is_binary(typed) do
    case Date.from_iso8601(typed) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp date(_), do: nil

  @doc "A moment as the local time in time zone `tz` (an unknown zone or none: as it is)."
  @spec local(DateTime.t(), String.t() | nil) :: DateTime.t()
  def local(at, tz) when is_binary(tz) do
    case DateTime.shift_zone(at, tz) do
      {:ok, l} -> l
      _ -> at
    end
  end

  def local(at, nil), do: at

  @doc "A local time in UTC (the first moment after a gap; an unknown zone: UTC)."
  @spec at(Date.t(), Time.t(), String.t() | nil) :: DateTime.t()
  def at(date, time, tz) do
    case DateTime.new(date, time, tz || "Etc/UTC") do
      {:ok, dt} -> DateTime.shift_zone!(dt, "Etc/UTC")
      {:gap, _, after_gap} -> DateTime.shift_zone!(after_gap, "Etc/UTC")
      {:ambiguous, first, _} -> DateTime.shift_zone!(first, "Etc/UTC")
      _ -> DateTime.new!(date, time, "Etc/UTC")
    end
  end
end
