defmodule QPBX.Web.Platform.TenantNumberFormatLive do
  @moduledoc """
  Platform admin: a tenant's number format, with its country, which the tenant cannot change (calls
  there are calls at home for its plan, and it decides its emergency routes).
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.NumberRuleFields

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    tenant = Core.get_tenant!(id)

    {:ok,
     socket
     |> assign(tenant: tenant, page_title: tenant.name)
     |> load()
     |> unless_moving()}
  end

  defp load(socket) do
    rule = rule(socket)

    assign(socket,
      own?: rule.tenant_id != nil,
      form: NumberRuleFields.to_form(Core.change_number_rule(rule))
    )
  end

  defp rule(socket),
    do: Core.number_rule(%Core.Scope{kind: :tenant, tenant_id: socket.assigns.tenant.id})

  @impl true
  def handle_event("pick_country", params, socket),
    do: {:noreply, assign(socket, form: NumberRuleFields.picked(rule(socket), params))}

  def handle_event("save", %{"rule" => params}, socket) do
    %{current_scope: scope, tenant: tenant, current_account: actor} = socket.assigns

    case Core.put_tenant_number_rule(scope, tenant.id, NumberRuleFields.params(params), actor) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, gettext("Saved.")) |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, form: NumberRuleFields.to_form(Map.put(cs, :action, :update)))}
    end
  end

  def handle_event("reset", _, socket) do
    %{current_scope: scope, tenant: tenant, current_account: actor} = socket.assigns
    {:ok, _} = Core.reset_tenant_number_rule(scope, tenant.id, actor)
    {:noreply, socket |> put_flash(:info, gettext("Back to the platform's default.")) |> load()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Number format of %{name}", name: @tenant.name)}
        <:subtitle>
          {gettext(
            "Its country decides which calls count as calls at home for its plan, and which emergency routes it has. Only the platform changes it."
          )}
        </:subtitle>
        <:actions>
          <.link navigate={~p"/platform/tenants/#{@tenant.id}"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("Back")}
          </.link>
        </:actions>
      </.header>
      <NumberRuleFields.tenant_form form={@form} country reset={@own?} />
    </Layouts.app>
    """
  end
end
