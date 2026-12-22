defmodule QPBX.Web.Reseller.NumbersLive do
  @moduledoc "Reseller admin: the numbers the platform gave the reseller (`/reseller/numbers`), each given to one of its organizations or taken back."
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.NumberParts

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(page_title: gettext("Numbers"), tenants: Core.list_reseller_tenants(scope))
     |> load()}
  end

  defp load(socket), do: assign(socket, dids: Core.list_dids(socket.assigns.current_scope))

  @impl true
  def handle_event("assign", %{"id" => id, "tenant_id" => tid}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    {:noreply,
     scope
     |> Core.assign_reseller_did(id, blank_to_nil(tid), actor)
     |> NumberParts.assigned(socket)
     |> load()}
  end

  defp name(tenants, id), do: Enum.find_value(tenants, &(&1.id == id && &1.name))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Numbers")}
        <:subtitle>
          {gettext(
            "Your phone numbers and the organization that has each one. An organization's admin chooses where its calls go; moving a number clears that."
          )}
        </:subtitle>
      </.header>
      <.live_component
        module={QPBX.Web.PagedTable}
        id="dids"
        rows={@dids}
        search={&"#{&1.number} #{name(@tenants, &1.tenant_id)}"}
        placeholder={gettext("Search by number or organization")}
        empty={gettext("No numbers yet: your provider gives them to you.")}
      >
        <:col :let={d} label={gettext("Number")}>
          <span class="font-semibold tabular-nums" dir="ltr">{d.number}</span>
          <span :if={d.alias_of_id} class="block text-xs text-muted">{gettext("Backup number")}</span>
        </:col>
        <:col :let={d} label={gettext("Organization")}>
          <NumberParts.owner did={d} tenants={@tenants} />
        </:col>
      </.live_component>
    </Layouts.app>
    """
  end
end
