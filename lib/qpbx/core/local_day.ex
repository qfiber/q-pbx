defmodule QPBX.Core.LocalDay do
  @moduledoc """
  When a day starts in a time zone, for filters and totals by the tenant's days; any other local
  time in UTC.
  """

  @doc "`date`'s midnight in time zone `tz`, in UTC."
  @spec start(Date.t(), String.t() | nil) :: DateTime.t()
  def start(date, tz), do: at(date, ~T[00:00:00], tz)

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
