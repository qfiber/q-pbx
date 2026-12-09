defmodule QPBX.Web.Chart do
  @moduledoc """
  Charts for report pages, plain HTML and CSS (no script). Colours are the `--chart-*` variables
  in `app.css`, checked for colour-blind readers against the light and the dark surface; keep a
  series' colour the same on every chart.
  """
  use Phoenix.Component
  use Gettext, backend: QPBX.Web.Gettext

  attr :id, :string, required: true
  attr :title, :string, required: true

  attr :series, :list,
    required: true,
    doc: "bottom to top: `%{key, label, color}`, the colour 1 to 3"

  attr :rows, :list, required: true, doc: "left to right: a map with every series' key"
  attr :name, :any, required: true, doc: "function: a row's name (the hour, the day)"

  @doc """
  Stacked columns, one per row: hovering or focusing a column shows its numbers, and the same
  numbers are in a table under the chart. Read left to right in every language (time runs so).
  """
  def columns(assigns) do
    n = length(assigns.rows)
    totals = Enum.map(assigns.rows, fn r -> Enum.sum(Enum.map(assigns.series, &r[&1.key])) end)
    assigns = assign(assigns, n: n, top: top(Enum.max(totals, fn -> 0 end)), every: ceil(n / 8))

    ~H"""
    <figure id={@id} class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-4 sm:p-5">
      <figcaption class="flex flex-wrap items-center justify-between gap-x-6 gap-y-2">
        <span class="font-semibold">{@title}</span>
        <ul class="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted">
          <li :for={s <- Enum.reverse(@series)} class="flex items-center gap-1.5">
            <span class="size-2.5 rounded-[2px]" style={"background: var(--chart-#{s.color})"}></span>
            {s.label}
          </li>
        </ul>
      </figcaption>
      <div class="mt-4 grid grid-cols-[auto_1fr] gap-x-2" dir="ltr">
        <div class="h-48 flex flex-col justify-between text-right text-xs text-muted tabular-nums -my-2">
          <span :for={tick <- [@top, div(@top, 2), 0]}>{tick}</span>
        </div>
        <div class="relative h-44">
          <div class="absolute inset-0 flex flex-col justify-between" aria-hidden="true">
            <div :for={_ <- 1..3} class="border-t border-base-300"></div>
          </div>
          <div class="absolute inset-0 flex">
            <div
              :for={{row, i} <- Enum.with_index(@rows)}
              class="group relative flex-1 min-w-0 flex flex-col-reverse items-center gap-[2px] rounded-t-[4px] hover:bg-base-200/70 focus:bg-base-200/70 outline-none"
              tabindex="0"
              role="img"
              aria-label={"#{@name.(row)}: " <> Enum.map_join(@series, ", ", &"#{&1.label} #{row[&1.key]}")}
            >
              <div
                :for={s <- @series}
                :if={row[s.key] > 0}
                class="w-3/5 max-w-6 [&:nth-last-child(2)]:rounded-t-[4px]"
                style={"height: calc(#{row[s.key] * 100 / @top}% - 2px); min-height: 2px; background: var(--chart-#{s.color})"}
              >
              </div>
              <div class={[
                "pointer-events-none absolute bottom-full mb-1 z-10 hidden group-hover:block group-focus:block",
                "w-max rounded-[8px] border border-hairline bg-base-100 px-3 py-2 text-xs shadow-card-hover",
                tip_side(i, @n)
              ]}>
                <p class="font-semibold">{@name.(row)}</p>
                <p :for={s <- Enum.reverse(@series)} class="flex items-center gap-2 mt-1">
                  <span class="w-3 h-0.5" style={"background: var(--chart-#{s.color})"}></span>
                  <span class="font-semibold tabular-nums">{row[s.key]}</span>
                  <span class="text-muted">{s.label}</span>
                </p>
              </div>
            </div>
          </div>
        </div>
        <span></span>
        <div class="mt-1 flex text-xs text-muted tabular-nums" aria-hidden="true">
          <span
            :for={{row, i} <- Enum.with_index(@rows)}
            class="flex-1 min-w-0 flex justify-center whitespace-nowrap overflow-visible"
          >
            <span :if={rem(i, @every) == 0}>{@name.(row)}</span>
          </span>
        </div>
      </div>
      <details class="mt-3 text-sm">
        <summary class="cursor-pointer text-secondary">{gettext("As a table")}</summary>
        <table class="table table-sm mt-2">
          <thead>
            <tr>
              <th></th>
              <th :for={s <- @series}>{s.label}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={row <- @rows}>
              <th class="font-normal" dir="ltr">{@name.(row)}</th>
              <td :for={s <- @series} class="tabular-nums">{row[s.key]}</td>
            </tr>
          </tbody>
        </table>
      </details>
    </figure>
    """
  end

  # A tooltip opens towards the middle, so the first and last columns' stay inside the chart.
  defp tip_side(i, n) when i < n / 3, do: "left-0"
  defp tip_side(i, n) when i >= n * 2 / 3, do: "right-0"
  defp tip_side(_, _), do: "left-1/2 -translate-x-1/2"

  # The axis' top: the next 2, 4, 10, 20, 40... (even, so its half is a whole number).
  defp top(max) do
    [1, 10, 100, 1_000, 10_000, 100_000]
    |> Enum.flat_map(&[2 * &1, 4 * &1, 6 * &1, 10 * &1])
    |> Enum.find(1_000_000, &(&1 >= max))
  end
end
