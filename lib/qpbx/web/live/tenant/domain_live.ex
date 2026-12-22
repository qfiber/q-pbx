defmodule QPBX.Web.Tenant.DomainLive do
  @moduledoc """
  Tenant admin: the company's own domain (`/app/domain`) next to its default address: the DNS
  record it needs, a check of where it points, and how phones may use it.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.{DomainCheck, DomainParts}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: gettext("Domain"))
     |> load(Core.my_tenant(socket.assigns.current_scope))}
  end

  defp load(socket, t),
    do:
      assign(socket,
        tenant: t,
        dns: nil,
        form: to_form(Core.change_tenant_domain(t), as: :domain)
      )

  @impl true
  def handle_event("save", %{"domain" => p}, socket) do
    %{tenant: t, current_account: actor} = socket.assigns

    case Core.update_tenant_domain(t, p, actor) do
      {:ok, t} ->
        {:noreply, socket |> load(t) |> put_flash(:info, gettext("Saved."))}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :update), as: :domain))}
    end
  end

  def handle_event("check_dns", _, socket),
    do: {:noreply, assign(socket, dns: DomainCheck.state(socket.assigns.tenant.custom_domain))}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Domain")}
        <:subtitle>
          {gettext("Your default address always works. Add a domain of your own if you want one.")}
        </:subtitle>
      </.header>
      <.form for={@form} id="domain-form" phx-submit="save">
        <.section
          title={gettext("Your own domain")}
          icon="hero-globe-alt"
          hint={
            gettext(
              "For the portal, and phones may register to it too. Phones set up by the portal keep the default address."
            )
          }
        >
          <p class="text-sm">
            {gettext("Default address:")}
            <span dir="ltr" class="font-mono" id="default-address">https://{@tenant.sip_domain}</span>
          </p>
          <div class="max-w-md">
            <.input
              field={@form[:custom_domain]}
              label={gettext("Your own domain")}
              placeholder="pbx.example.com"
              dir="ltr"
            />
          </div>
          <DomainParts.dns_help
            :if={@tenant.custom_domain}
            domain={@tenant.custom_domain}
            target={@tenant.sip_domain}
            dns={@dns}
          />
        </.section>
        <.form_actions><.button variant="primary">{gettext("Save")}</.button></.form_actions>
      </.form>
    </Layouts.app>
    """
  end
end
