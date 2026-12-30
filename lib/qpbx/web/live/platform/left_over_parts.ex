defmodule QPBX.Web.Platform.LeftOverParts do
  @moduledoc "The days of removed cells on the platform's Billing page, and what dropping them does (`QPBX.Billing.LeftOver`)."
  use QPBX.Web, :html

  attr :left_over, :list, required: true, doc: "of `QPBX.Directory.cells_left_over/0`"

  def removed(assigns) do
    ~H"""
    <.section
      title={gettext("Removed cells")}
      icon="hero-server-stack"
      hint={
        gettext(
          "Days these cells gave before they were removed, on no approved statement yet. What a cell gave of a whole month is billed here; dropped, the cell bills it itself. A month cannot be dropped when an organization of the cell is on an approved statement of it, or when the cell gave it under another name too."
        )
      }
    >
      <.table id="removed-cells" rows={@left_over} row_id={&"removed-cell-#{&1.id}"}>
        <:col :let={c} label={gettext("Cell")}><span dir="ltr">{c.name}</span></:col>
        <:col :let={c} label={gettext("Organizations")}>{c.companies}</:col>
        <:col :let={c} label={gettext("Months")}>{months(c.months)}</:col>
        <:action :let={c}>
          <button
            id={"drop-#{c.id}"}
            phx-click="drop_days"
            phx-value-id={c.id}
            data-confirm={confirm(c)}
            class="btn btn-ghost btn-sm text-error"
          >
            {gettext("Drop its days")}
          </button>
        </:action>
      </.table>
    </.section>
    """
  end

  defp confirm(c) do
    drop =
      gettext(
        "Drop the days of %{name} for %{months}? They cannot be brought back: the cell then bills these months itself.",
        name: c.name,
        months: months(c.months)
      )

    drop <> stay(c.stay)
  end

  @doc "What was dropped, and what was not, for the admin who did it (`QPBX.Directory.drop_days/2`)."
  def dropped(%{months: months, stay: stay}),
    do: gettext("The days of %{months} are dropped.", months: months(months)) <> stay(stay)

  defp stay([]), do: ""

  defp stay(months),
    do:
      " " <>
        gettext(
          "These months stay and are billed here: %{months}. Organizations of the cell are on approved statements of them, or the cell gave them under another name too.",
          months: months(months)
        )

  defp months(all), do: Enum.map_join(all, ", ", &local_time(&1, nil, :month))
end
