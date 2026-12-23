defmodule QPBX.Web.ReportParts do
  @moduledoc """
  What the report pages share (queues, calls): the range of days with its 7, 30 and 90 day
  buttons, a long range shown by week, figures and the CSV button. Reports take their days from
  `QPBX.Telephony.ReportRange`.
  """
  use QPBX.Web, :html
  alias QPBX.Web.ResellerController

  # More days than this are shown by week.
  @by_day 62

  @doc "The report's days as filters, with the page's other filters from `params`."
  @spec filters(map, map, [String.t()]) :: map
  def filters(report, params, others) do
    others
    |> Map.new(&{&1, params[&1] || ""})
    |> Map.merge(%{"from" => Date.to_iso8601(report.from), "to" => Date.to_iso8601(report.to)})
  end

  def bad_range, do: gettext("Choose a first day before the last one, at most a year apart.")

  attr :form, :any, required: true
  attr :filters, :map, required: true
  attr :path, :any, required: true, doc: "function: the page's path with these filters"
  attr :timezone, :string, required: true
  slot :inner_block, doc: "the page's other filters"

  def range(assigns) do
    ~H"""
    <div class="flex flex-wrap items-end gap-x-4 gap-y-2">
      <div class="join pb-3">
        <.link
          :for={
            {n, label} <- [
              {7, gettext("7 days")},
              {30, gettext("30 days")},
              {90, gettext("90 days")}
            ]
          }
          :key={n}
          id={"last-#{n}"}
          patch={@path.(last(@filters, n, @timezone))}
          class={[
            "join-item btn btn-sm",
            last(@filters, n, @timezone) == @filters && "btn-active"
          ]}
        >
          {label}
        </.link>
      </div>
      <.form for={@form} id="report-filter" phx-change="filter" phx-submit="filter" class="contents">
        <.input field={@form[:from]} type="date" label={gettext("From")} />
        <.input field={@form[:to]} type="date" label={gettext("To")} />
        {render_slot(@inner_block)}
      </.form>
    </div>
    """
  end

  # The last `n` days up to the tenant's today: what an empty range ends with.
  defp last(filters, n, timezone) do
    today = timezone |> DateTime.now!() |> DateTime.to_date()

    %{
      filters
      | "from" => Date.to_iso8601(Date.add(today, 1 - n)),
        "to" => Date.to_iso8601(today)
    }
  end

  attr :days, :list, required: true
  attr :hours, :list, required: true
  attr :series, :list, required: true, doc: "as `QPBX.Web.Chart.columns/1`"

  @doc "The calls by day (a long range by week) and by hour of the day."
  def charts(assigns) do
    ~H"""
    <div class="grid lg:grid-cols-2 gap-4">
      <QPBX.Web.Chart.columns
        id="by-day"
        title={if weekly?(@days), do: gettext("Calls by week"), else: gettext("Calls by day")}
        series={@series}
        rows={periods(@days)}
        name={&local_time(&1.day, nil, :day)}
      />
      <QPBX.Web.Chart.columns
        id="by-hour"
        title={gettext("Calls by hour of the day")}
        series={@series}
        rows={@hours}
        name={&(String.pad_leading(to_string(&1.hour), 2, "0") <> ":00")}
      />
    </div>
    """
  end

  defp weekly?(days), do: length(days) > @by_day

  # A long range by week (from its Monday), so each column stays readable.
  defp periods(days) do
    if weekly?(days),
      do: days |> Enum.chunk_by(&Date.beginning_of_week(&1.day)) |> Enum.map(&week/1),
      else: days
  end

  defp week([%{day: first} | _] = days) do
    days
    |> Enum.map(&Map.delete(&1, :day))
    |> Enum.reduce(&Map.merge(&1, &2, fn _key, a, b -> a + b end))
    |> Map.put(:day, first)
  end

  attr :month, Date, required: true
  attr :path, :any, required: true, doc: "function: the page's path for a month (`YYYY-MM`)"

  @doc "A month with the one before and the one after."
  def month_nav(assigns) do
    ~H"""
    <nav class="flex items-center gap-2" aria-label={gettext("Month")}>
      <.link
        patch={@month |> Date.add(-1) |> ResellerController.name() |> @path.()}
        class="btn btn-ghost btn-sm btn-square"
        id="month-before"
        aria-label={gettext("Month before")}
      >
        <.icon name="hero-chevron-left" class="size-4 rtl:rotate-180" />
      </.link>
      <span class="font-semibold tabular-nums" dir="ltr" id="month">
        {ResellerController.name(@month)}
      </span>
      <.link
        patch={@month |> Date.end_of_month() |> Date.add(1) |> ResellerController.name() |> @path.()}
        class="btn btn-ghost btn-sm btn-square"
        id="month-after"
        aria-label={gettext("Month after")}
      >
        <.icon name="hero-chevron-right" class="size-4 rtl:rotate-180" />
      </.link>
    </nav>
    """
  end

  attr :v, :any, required: true
  @doc "A figure in a table."
  def n(assigns), do: ~H|<span class="tabular-nums" dir="ltr">{@v}</span>|

  attr :id, :string, required: true
  attr :href, :string, required: true

  def csv(assigns) do
    ~H"""
    <.link href={@href} class="btn btn-sm mt-3" id={@id}>
      <.icon name="hero-arrow-down-tray" class="size-4" /> {gettext("Export CSV")}
    </.link>
    """
  end

  def percent(_part, 0), do: "—"
  def percent(part, all), do: "#{round(part * 100 / all)}%"

  def seconds(nil), do: "—"
  def seconds(n), do: duration(n)
end
