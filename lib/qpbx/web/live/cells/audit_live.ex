defmodule QPBX.Web.Cells.AuditLive do
  @moduledoc """
  On a directory: the audit log of all cells and its own, newest first, by company, for a platform admin (`/platform/cells/audit`); for a
  reseller's (`/reseller/cells/audit`) its own and its companies'.
  """
  use QPBX.Web, :live_view
  import QPBX.Web.AuditTable
  alias QPBX.{Core, Directory}
  alias QPBX.Web.{CellHistory, CellsParts}

  @impl true
  def mount(_params, _session, socket) do
    platform? = socket.assigns.current_scope.kind == :platform

    socket =
      assign(socket,
        page_title: gettext("Audit log"),
        platform?: platform?,
        base: if(platform?, do: ~p"/platform/cells/audit", else: ~p"/reseller/cells/audit"),
        own: if(platform?, do: ~p"/platform/audit", else: ~p"/reseller/audit"),
        cells: Directory.cells_of(socket.assigns.current_scope),
        companies: []
      )

    %{current_scope: scope, current_account: %{id: by}} = socket.assigns

    # For the filter, beside the entries.
    if platform? and connected?(socket),
      do: {:ok, start_async(socket, :companies, fn -> companies(scope, by) end)},
      else: {:ok, socket}
  end

  defp companies(scope, by) do
    own = for t <- Core.list_tenants(), do: {t.name, t.id}
    there = for t <- Directory.all_companies(scope, by).rows, do: {"#{t.name} (#{t.cell})", t.id}
    Enum.sort_by(own ++ there, fn {name, _} -> String.downcase(name) end)
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tenant =
      with true <- socket.assigns.platform?,
           {:ok, id} <- Ecto.UUID.cast(params["tenant"]),
           do: id,
           else: (_ -> nil)

    before = CellsParts.before(params)
    cell = CellsParts.chosen(params, socket.assigns.cells)
    asked = %{before: before, cell: cell}
    asked = if tenant, do: Map.put(asked, :tenant, tenant), else: asked
    own = &CellHistory.answer("audit", &1)

    {:noreply,
     socket
     |> assign(
       filters: %{"tenant" => tenant, "cell" => CellsParts.chosen_name(cell)},
       before: before,
       answer: nil
     )
     |> CellsParts.ask(&Directory.all_history("audit", &1, asked, own, &2))}
  end

  @impl true
  def handle_event("filter", %{"f" => f}, socket),
    do: {:noreply, push_patch(socket, to: CellsParts.page_path(socket.assigns.base, f))}

  @impl true
  def handle_async(:cells, {:ok, answer}, socket), do: {:noreply, assign(socket, answer: answer)}

  def handle_async(:companies, {:ok, companies}, socket),
    do: {:noreply, assign(socket, companies: companies)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@page_title}
        <:subtitle>
          {gettext("Every change in all cells and on the directory, newest first.")}
        </:subtitle>
      </.header>
      <.form
        :let={f}
        for={to_form(@filters, as: :f)}
        id="audit-filter"
        phx-change="filter"
        class="flex flex-wrap gap-2"
      >
        <.input
          field={f[:cell]}
          type="select"
          label={gettext("Cell")}
          options={CellsParts.cell_choices(@cells)}
        />
        <.input
          :if={@platform?}
          field={f[:tenant]}
          type="select"
          label={gettext("Organization")}
          options={[{gettext("All"), ""} | @companies]}
        />
      </.form>
      <CellsParts.silent answer={@answer} scope={@current_scope} />
      <.audit_table :if={@answer} id="cell-audit" entries={@answer.rows} emails={%{}} tenants={%{}}>
        <:col :let={a} label={gettext("Cell")}><CellsParts.cell_name cell={a.cell} /></:col>
        <:action :let={a}>
          <CellsParts.open_row scope={@current_scope} row={a} page="audit" own={@own} />
        </:action>
      </.audit_table>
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
