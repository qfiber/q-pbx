defmodule QPBX.Web.Reseller.CallsLive do
  @moduledoc "Reseller admin: the calls in progress of all its organizations (`/reseller/calls`)."
  use QPBX.Web, :live_view
  alias QPBX.{Core, Telephony}
  alias QPBX.Web.LiveCallsParts

  @impl true
  def mount(_params, _session, socket) do
    LiveCallsParts.tick(socket)
    tenants = Core.list_reseller_tenants(socket.assigns.current_scope)

    {:ok,
     socket
     |> assign(page_title: gettext("Live calls"), tenants: Map.new(tenants, &{&1.id, &1.name}))
     |> load()}
  end

  defp load(socket),
    do: assign(socket, calls: Telephony.list_live_calls(socket.assigns.current_scope))

  @impl true
  def handle_info(:tick, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Live calls")}
        <:subtitle>
          {gettext(
            "Your organizations' calls in progress, updated every 2 seconds. To end or move one, open its organization's portal."
          )}
        </:subtitle>
      </.header>
      <LiveCallsParts.calls calls={@calls} tenants={@tenants} hangup={false} />
    </Layouts.app>
    """
  end
end
