defmodule QPBX.Web.Cells.CompaniesLive do
  @moduledoc """
  On a directory: the companies of all cells for a platform admin (`/platform/cells/companies`), its own for a
  reseller's (`/reseller/cells/companies`), only read; each is changed in its cell. A new one (`/new`) starts with
  choosing the cell; the platform is offered the one with the fewest extensions first.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Directory}
  alias QPBX.Web.CellsParts

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    platform? = scope.kind == :platform

    {:ok,
     socket
     |> assign(
       platform?: platform?,
       base:
         if(platform?, do: ~p"/platform/cells/companies", else: ~p"/reseller/cells/companies"),
       # Of an installation that was one before it became the directory.
       own: if(platform?, do: ~p"/platform/tenants", else: ~p"/reseller/tenants"),
       own_count: length(own(scope)),
       resellers:
         if(platform?,
           do: Map.new(Core.list_resellers(), fn {r, _} -> {r.id, r.name} end),
           else: %{}
         ),
       cells: length(Directory.joined_cells()),
       answer: nil
     )
     |> CellsParts.ask(&Directory.all_companies/2)}
  end

  defp own(%{kind: :platform}), do: Core.list_tenants()
  defp own(scope), do: Core.list_reseller_tenants(scope)

  @impl true
  def handle_params(_params, _url, socket) do
    title =
      if socket.assigns.live_action == :new,
        do: gettext("New organization"),
        else: gettext("Organizations")

    {:noreply, assign(socket, page_title: title)}
  end

  @impl true
  def handle_async(:cells, {:ok, answer}, socket) do
    rows =
      for r <- Enum.sort_by(answer.rows, &{String.downcase(&1.name), &1.cell}),
          do: Map.put(r, :reseller, reseller(socket.assigns.resellers, r))

    {:noreply, assign(socket, answer: %{answer | rows: rows}, choices: choices(socket, answer))}
  end

  # One a cell has for itself has no name here.
  defp reseller(_names, %{reseller_id: nil}), do: nil
  defp reseller(names, %{reseller_id: id}), do: names[id] || gettext("This cell's own")

  defp choices(%{assigns: %{platform?: platform?}}, answer) do
    held = Enum.group_by(answer.rows, & &1.cell)

    choices =
      for name <- answer.answered do
        rows = held[name] || []
        extensions = rows |> Enum.map(& &1.extensions) |> Enum.sum()
        %{name: name, companies: length(rows), extensions: extensions}
      end

    # A reseller sees its own only: they do not tell how full a cell is.
    if platform?, do: Enum.sort_by(choices, &{&1.extensions, &1.companies}), else: choices
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@page_title}
        <:subtitle>
          {if @live_action == :new,
            do: gettext("Choose the cell it lives in. It is made there, signed in as you are here."),
            else: gettext("In all cells. Each is changed in its own cell.")}
        </:subtitle>
        <:actions>
          <.link
            :if={@live_action == :index && @platform?}
            navigate={~p"/platform/cells/moves"}
            class="btn btn-sm"
            id="moves"
          >
            {gettext("Moves between cells")}
          </.link>
          <.button
            :if={@live_action == :index}
            patch={@base <> "/new"}
            variant="primary"
            id="new-tenant"
          >
            <.icon name="hero-plus" class="size-4" /> {gettext("New organization")}
          </.button>
          <.link :if={@live_action == :new} patch={@base} class="btn btn-ghost btn-sm">
            {gettext("All organizations")}
          </.link>
        </:actions>
      </.header>
      <CellsParts.silent answer={@answer} scope={@current_scope} />

      <.table
        :if={@live_action == :new && @answer && @choices != []}
        id="choose-cell"
        rows={@choices}
        row_id={&"choose-#{&1.name}"}
      >
        <:col :let={c} label={gettext("Cell")}>
          <span class="font-medium" dir="ltr">{c.name}</span>
          <.chip :if={@platform? && tl(@choices) != [] && c == hd(@choices)} tone={:ok}>
            {gettext("Most room")}
          </.chip>
        </:col>
        <:col :let={c} label={gettext("Organizations")}>{c.companies}</:col>
        <:col :let={c} label={gettext("Extensions")}>{c.extensions}</:col>
        <:action :let={c}>
          <CellsParts.open
            scope={@current_scope}
            cell={c.name}
            page="new_company"
            id={"new-in-#{c.name}"}
            class={["btn btn-sm", c == hd(@choices) && "btn-primary"]}
          >
            {gettext("Open cell")}
          </CellsParts.open>
        </:action>
      </.table>

      <.live_component
        :if={@live_action == :index && @answer && @answer.answered != []}
        module={PagedTable}
        id="companies"
        rows={@answer.rows}
        search={&"#{&1.name} #{&1.sip_domain} #{&1.cell} #{&1.reseller}"}
        placeholder={gettext("Search by name or domain")}
        empty={CellsParts.empty(@answer)}
        row_id={&"company-#{&1.cell}-#{&1.id}"}
      >
        <:col :let={t} label={gettext("Organization")}>
          <span class="font-semibold">{t.name}</span>
          <.chip :if={t.suspended} tone={:warm}>{gettext("Suspended")}</.chip>
          <span class="block text-xs text-muted" dir="ltr">{t.sip_domain}</span>
        </:col>
        <:col :let={t} label={gettext("Cell")}><span dir="ltr">{t.cell}</span></:col>
        <:col :let={t} :if={@platform?} label={gettext("Reseller")}>{t.reseller}</:col>
        <:col :let={t} label={gettext("Plan")}>
          <.chip :if={t.plan}>{t.plan}</.chip>
        </:col>
        <:col :let={t} label={gettext("Extensions")}>{t.extensions}</:col>
        <:col :let={t} label={gettext("Numbers")}>{t.numbers}</:col>
        <:action :let={t}>
          <.link
            :if={@platform? && @cells > 1}
            navigate={~p"/platform/cells/moves/new/#{t.id}"}
            id={"move-#{t.id}"}
            class="btn btn-ghost btn-sm"
          >
            {gettext("Move")}
          </.link>
          <CellsParts.open
            scope={@current_scope}
            cell={t.cell}
            page="company"
            of={t.id}
            id={"open-#{t.cell}-#{t.id}"}
            class="btn btn-sm"
          >
            {gettext("Open cell")}
          </CellsParts.open>
        </:action>
      </.live_component>

      <.link
        :if={@live_action == :index && @own_count > 0}
        navigate={@own}
        id="own-companies"
        class="link text-sm"
      >
        {gettext("Organizations on the directory itself: %{n}", n: @own_count)}
      </.link>
    </Layouts.app>
    """
  end
end
