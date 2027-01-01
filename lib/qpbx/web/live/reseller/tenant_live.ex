defmodule QPBX.Web.Reseller.TenantLive do
  @moduledoc """
  Reseller admin: one of its organizations (`/reseller/tenants/:id`): name, plan, region, limits
  below the plan's, suspend, delete. Every change reads it in the reseller's scope again.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.TenantParts

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {:ok, socket |> load(id) |> unless_moving()}
  end

  defp load(socket, id) do
    scope = socket.assigns.current_scope
    tenant = Core.get_reseller_tenant!(scope, id)
    offered = Core.offered_plans(Core.list_reseller_plans(scope))

    assign(socket,
      page_title: tenant.name,
      tenant: tenant,
      plans: Enum.uniq_by([tenant.plan | offered], & &1.id),
      suspended?: Core.suspended?(tenant),
      classes: Core.list_destination_classes(),
      form: TenantParts.tenant_form(Core.change_tenant(tenant))
    )
  end

  @impl true
  def handle_event("save", %{"tenant" => params}, socket) do
    %{current_scope: scope, tenant: t, current_account: actor} = socket.assigns
    attrs = Map.put(params, "limit_overrides", TenantParts.overrides(params))

    case Core.update_reseller_tenant(scope, t.id, attrs, actor) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, gettext("Saved.")) |> load(t.id)}

      {:error, cs} ->
        {:noreply, assign(socket, form: TenantParts.tenant_form(Map.put(cs, :action, :validate)))}
    end
  end

  def handle_event(action, _, socket) when action in ~w(suspend resume) do
    socket = load(socket, socket.assigns.tenant.id)
    %{tenant: t, current_account: actor} = socket.assigns

    case apply(Core, String.to_existing_atom(action), [t, actor]) do
      {:ok, _} -> {:noreply, load(socket, t.id)}
      {:error, :suspended_by_platform} -> {:noreply, by_platform(socket)}
    end
  end

  def handle_event("delete", %{"delete" => %{"confirm" => typed}}, socket) do
    socket = load(socket, socket.assigns.tenant.id)

    if socket.assigns.tenant.suspended_by == "platform",
      do: {:noreply, by_platform(socket)},
      else: {:noreply, TenantParts.delete(socket, typed, ~p"/reseller/tenants")}
  end

  defp by_platform(socket),
    do: put_flash(socket, :error, gettext("Your provider suspended this organization: ask them."))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <header class="flex flex-wrap items-center justify-between gap-3 pb-2">
        <TenantParts.title tenant={@tenant} suspended?={@suspended?} />
        <div class="flex flex-wrap gap-2">
          <.link
            href={~p"/reseller/tenants/#{@tenant.id}/open"}
            method="post"
            class="btn btn-primary btn-sm"
            id="open-portal"
          >
            <.icon name="hero-arrow-top-right-on-square" class="size-4 rtl:-scale-x-100" />
            {gettext("Open portal as admin")}
          </.link>
          <TenantParts.suspend_button tenant={@tenant} />
          <.link navigate={~p"/reseller/tenants"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" />
            {gettext("All organizations")}
          </.link>
        </div>
      </header>
      <TenantParts.moving_note tenant={@tenant} />

      <.form for={@form} id="tenant-form" phx-submit="save">
        <div class="divide-y divide-base-300">
          <.section title={gettext("Details")} icon="hero-building-office-2">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input field={@form[:name]} label={gettext("Organization name")} required />
              <.input
                field={@form[:plan_id]}
                type="select"
                label={gettext("Plan")}
                options={Enum.map(@plans, &{&1.name, &1.id})}
              />
              <TenantParts.region form={@form} />
            </div>
          </.section>
          <TenantParts.limits form={@form} plan={@tenant.plan} classes={@classes} />
        </div>
        <.form_actions><.button variant="primary">{gettext("Save")}</.button></.form_actions>
      </.form>

      <TenantParts.delete_form tenant={@tenant} />
    </Layouts.app>
    """
  end
end
