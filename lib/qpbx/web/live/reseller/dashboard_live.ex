defmodule QPBX.Web.Reseller.DashboardLive do
  @moduledoc "A reseller admin's home (`/reseller`): its organizations against its limits."
  use QPBX.Web, :live_view
  alias QPBX.Core

  @impl true
  def mount(_params, _session, socket) do
    reseller = Core.get_reseller!(socket.assigns.current_scope.reseller_id)

    if is_nil(reseller.onboarded_at),
      do: {:ok, push_navigate(socket, to: ~p"/reseller/welcome")},
      else: mounted(socket, reseller)
  end

  defp mounted(socket, reseller) do
    {:ok,
     assign(socket,
       page_title: gettext("Dashboard"),
       reseller: reseller,
       tenants: Core.reseller_tenants(reseller)
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@reseller.name}
        <:subtitle>{gettext("Your organizations and what is left of your limits.")}</:subtitle>
      </.header>
      <div class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
        <QPBX.Web.Dashboard.stat
          id="stat-tenants"
          icon="hero-building-office-2"
          label={gettext("Organizations")}
          value={limit_text(length(@tenants), @reseller.max_tenants)}
        />
      </div>
    </Layouts.app>
    """
  end

  defp limit_text(n, nil), do: to_string(n)
  defp limit_text(n, max), do: gettext("%{n} of %{max}", n: n, max: max)
end
