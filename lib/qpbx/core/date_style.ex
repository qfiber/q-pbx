defmodule QPBX.Core.DateStyle do
  @moduledoc """
  How people read dates and times (#73): day/month/year, month/day/year or year-month-day, on a
  24- or 12-hour clock; a company's own, else the platform's. Programs (the API, webhooks, CSV
  files) always get ISO 8601.

  A page sets the reader's once (`put/1`, kept in the process as the language is); `text/3` then
  writes a time that way. Where nothing was set, the platform's.
  """
  alias QPBX.Core.{PlatformSettings, Tenant}
  alias QPBX.Repo

  @enforce_keys [:date, :clock]
  defstruct [:date, :clock, zone: nil]

  @type t :: %__MODULE__{date: String.t(), clock: String.t(), zone: String.t() | nil}
  @type shape ::
          :datetime | :seconds | :date | :day | :day_time | :month | :clock | :clock_seconds

  @dates ~w(dmy mdy ymd)
  @clocks ~w(24 12)

  def dates, do: @dates
  def clocks, do: @clocks

  @doc "A company's style and zone (a tenant, or its id), or the platform's (nil)."
  @spec of(Tenant.t() | Ecto.UUID.t() | nil) :: t()
  def of(id) when is_binary(id), do: of(Repo.get(Tenant, id))

  def of(tenant) do
    p = Repo.get!(PlatformSettings, true)

    %__MODULE__{
      date: (tenant && tenant.date_format) || p.date_format,
      clock: (tenant && tenant.clock) || p.clock,
      zone: if(tenant, do: tenant.timezone, else: p.default_timezone)
    }
  end

  @doc "The style this process writes in from now on."
  @spec put(t()) :: :ok
  def put(%__MODULE__{} = style) do
    Process.put(__MODULE__, style)
    :ok
  end

  @spec current() :: t()
  def current, do: Process.get(__MODULE__) || of(nil)

  @doc """
  A time (UTC) in `zone`, or in the style's own when nil; "UTC" follows when neither is known.
  A date or a time of day is written as it is.
  """
  @spec text(DateTime.t() | Date.t() | Time.t(), String.t() | nil, shape(), t() | nil) ::
          String.t()
  def text(at, zone, shape, style \\ nil)

  def text(%DateTime{} = at, zone, shape, style) do
    style = style || current()
    format = format(shape, style)

    case (zone || style.zone) && DateTime.shift_zone(at, zone || style.zone) do
      {:ok, local} -> Calendar.strftime(local, format)
      _ when shape in [:date, :day, :month] -> Calendar.strftime(at, format)
      _ -> Calendar.strftime(at, format <> " UTC")
    end
  end

  def text(at, _zone, shape, style),
    do: Calendar.strftime(at, format(shape, style || current()))

  @doc "A time with its zone's short name: \"03/12/2026 10:53 IST\" (UTC when the zone is unknown)."
  @spec named(DateTime.t(), String.t(), shape(), t()) :: String.t()
  def named(at, zone, shape, style) do
    local =
      case DateTime.shift_zone(at, zone) do
        {:ok, local} -> local
        _ -> at
      end

    Calendar.strftime(local, format(shape, style)) <> " " <> local.zone_abbr
  end

  defp format(:datetime, s), do: format(:date, s) <> " " <> format(:clock, s)
  defp format(:seconds, s), do: format(:date, s) <> " " <> format(:clock_seconds, s)
  defp format(:day_time, s), do: format(:day, s) <> " " <> format(:clock, s)
  defp format(:date, %{date: "mdy"}), do: "%m/%d/%Y"
  defp format(:date, %{date: "ymd"}), do: "%Y-%m-%d"
  defp format(:date, _), do: "%d/%m/%Y"
  defp format(:day, %{date: "dmy"}), do: "%d/%m"
  defp format(:day, %{date: "ymd"}), do: "%m-%d"
  defp format(:day, _), do: "%m/%d"
  defp format(:month, %{date: "ymd"}), do: "%Y-%m"
  defp format(:month, _), do: "%m/%Y"
  defp format(:clock, %{clock: "12"}), do: "%-I:%M %p"
  defp format(:clock, _), do: "%H:%M"
  defp format(:clock_seconds, %{clock: "12"}), do: "%-I:%M:%S %p"
  defp format(:clock_seconds, _), do: "%H:%M:%S"
end
