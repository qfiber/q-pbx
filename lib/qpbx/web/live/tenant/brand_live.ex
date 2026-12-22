defmodule QPBX.Web.Tenant.BrandLive do
  @moduledoc """
  Tenant admin: the company's own brand (`/app/brand`): name, support contacts and logos, shown
  in its portal and emails instead of its reseller's or the platform's. Needs the plan's
  `branding` feature; without it the page says so.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.BrandParts

  @impl true
  def mount(_params, _session, socket) do
    tenant = Core.my_tenant(socket.assigns.current_scope)

    {:ok,
     socket
     |> assign(page_title: gettext("Brand"), in_plan: Core.plan_feature?(tenant, "branding"))
     |> load(tenant)
     |> BrandParts.allow_logos()}
  end

  defp load(socket, t),
    do: assign(socket, tenant: t, form: to_form(Core.change_tenant_brand(t), as: :brand))

  @impl true
  def handle_event("validate", %{"brand" => p}, socket) do
    cs = socket.assigns.tenant |> Core.change_tenant_brand(p) |> Map.put(:action, :validate)
    {:noreply, assign(socket, form: to_form(cs, as: :brand))}
  end

  def handle_event("validate", _, socket), do: {:noreply, socket}

  def handle_event("save", %{"brand" => p}, socket) do
    %{tenant: t, current_account: actor} = socket.assigns

    case Core.update_tenant_brand(t, p, actor) do
      {:ok, t} ->
        {:noreply, socket |> load(t) |> put_flash(:info, gettext("Saved."))}

      {:error, :not_in_plan} ->
        {:noreply, put_flash(socket, :error, gettext("Your plan does not include this."))}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(cs, as: :brand))}
    end
  end

  def handle_event("upload_logo", %{"theme" => theme}, socket) do
    case BrandParts.save_logo(socket, socket.assigns.tenant, theme) do
      {:ok, t} -> {:noreply, socket |> load(t) |> put_flash(:info, gettext("Logo saved."))}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("remove_logos", _, socket) do
    %{tenant: t, current_account: actor} = socket.assigns
    {:noreply, load(socket, BrandParts.remove_logos(t, actor))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Brand")}
        <:subtitle>
          {gettext("Your own name and logo in the portal and in its emails.")}
        </:subtitle>
      </.header>

      <p
        :if={!@in_plan}
        id="brand-not-in-plan"
        class="rounded-[10px] bg-warm-pale text-warm-ink p-3 text-sm"
      >
        {gettext("Your plan does not include your own brand: ask your provider.")}
      </p>

      <div :if={@in_plan} class="space-y-6">
        <BrandParts.name form={@form} />
        <BrandParts.logo owner={@tenant} uploads={@uploads} />
        <.button
          :if={@tenant.logo_light || @tenant.logo_dark}
          type="button"
          phx-click="remove_logos"
          id="remove-logos"
          class="btn btn-ghost text-error"
        >
          {gettext("Remove the logos")}
        </.button>
      </div>
    </Layouts.app>
    """
  end
end
