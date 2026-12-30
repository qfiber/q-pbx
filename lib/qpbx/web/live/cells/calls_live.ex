defmodule QPBX.Web.Cells.CallsLive do
  @moduledoc """
  On a directory: the calls in progress in all cells for a platform admin (`/platform/cells/calls`), its companies'
  for a reseller's (`/reseller/cells/calls`), only read. Asked again a few seconds after each answer, so a slow cell
  is not asked twice at once.
  """
  use QPBX.Web, :live_view
  alias QPBX.Directory
  alias QPBX.Web.{CellsParts, LiveCallsParts}

  @again 3_000

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, socket |> assign(page_title: gettext("Live calls"), answer: nil) |> ask()}

  defp ask(socket), do: CellsParts.ask(socket, &Directory.all_calls/2)

  @impl true
  def handle_async(:cells, {:ok, answer}, socket) do
    Process.send_after(self(), :ask, @again)
    {:noreply, assign(socket, answer: answer)}
  end

  @impl true
  def handle_info(:ask, socket), do: {:noreply, ask(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@page_title}
        <:subtitle>
          {gettext("In all cells, updated every few seconds. To end or diagnose one, open its cell.")}
        </:subtitle>
      </.header>
      <CellsParts.silent answer={@answer} scope={@current_scope} />
      <.live_component
        :if={@answer && @answer.answered != []}
        module={PagedTable}
        id="cell-calls"
        rows={@answer.rows}
        search={&"#{&1.company} #{&1.cell} #{&1.from} #{&1.to}"}
        placeholder={gettext("Search by number or organization")}
        empty={
          if @answer.silent == [], do: gettext("No calls right now."), else: CellsParts.empty(@answer)
        }
      >
        <:col :let={c} label={gettext("Organization")}>{c.company}</:col>
        <:col :let={c} label={gettext("Cell")}><span dir="ltr">{c.cell}</span></:col>
        <:col :let={c} label={gettext("Call")}><LiveCallsParts.parties call={c} /></:col>
        <:col :let={c} label={gettext("Direction")}>{LiveCallsParts.direction(c.direction)}</:col>
        <:col :let={c} label={gettext("State")}><LiveCallsParts.state call={c} /></:col>
        <:col :let={c} label={gettext("Since")}><LiveCallsParts.since call={c} /></:col>
        <:action :let={c}>
          <CellsParts.open scope={@current_scope} cell={c.cell} page="calls" class="btn btn-sm">
            {gettext("Open cell")}
          </CellsParts.open>
        </:action>
      </.live_component>
    </Layouts.app>
    """
  end
end
