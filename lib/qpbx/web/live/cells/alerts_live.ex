defmodule QPBX.Web.Cells.AlertsLive do
  @moduledoc """
  On a directory: the alerts of all cells and its own, the open ones first, for a platform admin (`/platform/cells/alerts`), its
  companies' for a reseller's (`/reseller/cells/alerts`), only read: each is acknowledged and resolved where it is.
  """
  use QPBX.Web, :live_view

  import QPBX.Web.Account.NotificationsLive,
    only: [category_label: 1, severity_label: 1, state_label: 1]

  alias QPBX.Directory
  alias QPBX.Notify.Catalogue
  alias QPBX.Web.{CellHistory, CellsParts}

  @impl true
  def mount(_params, _session, socket) do
    platform? = socket.assigns.current_scope.kind == :platform

    {:ok,
     assign(socket,
       page_title: gettext("Alerts"),
       platform?: platform?,
       base: if(platform?, do: ~p"/platform/cells/alerts", else: ~p"/reseller/cells/alerts"),
       cells: Directory.cells_of(socket.assigns.current_scope),
       choices: %{
         "state" => ~w(open acknowledged resolved),
         "category" => Catalogue.categories(),
         "severity" => Catalogue.severities()
       }
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters =
      for {f, values} <- socket.assigns.choices,
          params[f] in values,
          into: %{},
          do: {f, params[f]}

    before = CellsParts.before(params)
    cell = CellsParts.chosen(params, socket.assigns.cells)

    asked =
      filters
      |> Map.new(fn {f, v} -> {String.to_existing_atom(f), v} end)
      |> Map.merge(%{before: before, cell: cell})

    own = &CellHistory.answer("alerts", &1)
    filters = Map.put(filters, "cell", CellsParts.chosen_name(cell))

    {:noreply,
     socket
     |> assign(filters: filters, before: before, answer: nil)
     |> CellsParts.ask(&Directory.all_history("alerts", &1, asked, own, &2))}
  end

  @impl true
  def handle_event("filter", %{"f" => f}, socket),
    do: {:noreply, push_patch(socket, to: CellsParts.page_path(socket.assigns.base, f))}

  @impl true
  def handle_async(:cells, {:ok, answer}, socket), do: {:noreply, assign(socket, answer: answer)}

  # A language the cell does not have yet: in English.
  defp text(alert, locale), do: alert.texts[locale] || alert.texts["en"]

  defp filter(assigns) do
    ~H"""
    <select name={"f[#{@name}]"} aria-label={@any} class="select select-sm">
      <option value="">{@any}</option>
      <option :for={v <- @choices[@name]} value={v} selected={@filters[@name] == v}>
        {@label.(v)}
      </option>
    </select>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@page_title}
        <:subtitle>
          {gettext("In all cells, the open ones first. Acknowledge and resolve one in its cell.")}
        </:subtitle>
        <:actions>
          <.link :if={@platform?} navigate={~p"/platform/alerts"} id="own-alerts" class="btn btn-sm">
            {gettext("The directory's own and who is told")}
          </.link>
        </:actions>
      </.header>
      <form id="alert-filter" phx-change="filter" class="flex flex-wrap gap-2">
        <select name="f[cell]" aria-label={gettext("Cell")} class="select select-sm">
          {Phoenix.HTML.Form.options_for_select(CellsParts.cell_choices(@cells), @filters["cell"])}
        </select>
        <.filter
          name="state"
          any={gettext("Any state")}
          label={&state_label/1}
          choices={@choices}
          filters={@filters}
        />
        <.filter
          name="category"
          any={gettext("Any category")}
          label={&category_label/1}
          choices={@choices}
          filters={@filters}
        />
        <.filter
          name="severity"
          any={gettext("Any severity")}
          label={&severity_label/1}
          choices={@choices}
          filters={@filters}
        />
      </form>
      <CellsParts.silent answer={@answer} scope={@current_scope} />
      <.live_component
        :if={@answer}
        module={PagedTable}
        id="cell-alerts"
        rows={@answer.rows}
        row_id={&"alert-#{&1.cell}-#{&1.id}"}
        search={&"#{elem(text(&1, @locale), 0)} #{&1.company} #{&1.cell}"}
        placeholder={gettext("Search alerts")}
        empty={
          if @answer.silent == [],
            do: gettext("No alerts. All clear."),
            else: CellsParts.empty(@answer)
        }
      >
        <:col :let={a} label={gettext("Alert")}>
          <span class="font-medium" dir="auto">{elem(text(a, @locale), 0)}</span>
          <.chip :if={a.count > 1} tone={:plain} class="ms-1">×{a.count}</.chip>
          <span class="block text-sm text-muted" dir="auto">{elem(text(a, @locale), 1)}</span>
          <span class="block text-xs text-muted" dir="ltr">
            {local_time(a.inserted_at, nil, :datetime)}
          </span>
        </:col>
        <:col :let={a} label={gettext("Organization")}>{a.company}</:col>
        <:col :let={a} label={gettext("Cell")}><CellsParts.cell_name cell={a.cell} /></:col>
        <:col :let={a} label={gettext("Severity")}>
          <.chip tone={severity_tone(a.severity)}>{severity_label(a.severity)}</.chip>
        </:col>
        <:col :let={a} label={gettext("State")}>
          <.chip tone={state_tone(a.state)}>{state_label(a.state)}</.chip>
        </:col>
        <:action :let={a}>
          <CellsParts.open_row
            scope={@current_scope}
            row={a}
            page="alert"
            of={a.id}
            own={if @platform?, do: ~p"/platform/alerts/#{a.id}", else: ~p"/reseller/alerts/#{a.id}"}
          />
        </:action>
      </.live_component>
      <CellsParts.pages
        :if={@answer}
        older={@answer.older}
        path={&CellsParts.page_path(@base, Map.put(@filters, "before", &1))}
        first?={@before == nil}
      />
    </Layouts.app>
    """
  end
end
