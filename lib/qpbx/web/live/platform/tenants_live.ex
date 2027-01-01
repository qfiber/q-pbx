defmodule QPBX.Web.Platform.TenantsLive do
  @moduledoc """
  Organizations listed, and created with their first admin: all of them for a platform admin
  (`/platform/tenants`), a reseller's own within its plans and limits for its admin
  (`/reseller/tenants`).
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Directory}
  alias QPBX.Web.TenantParts

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     assign(socket,
       base: if(reseller?(scope), do: ~p"/reseller/tenants", else: ~p"/platform/tenants"),
       reseller?: reseller?(scope),
       tenants: tenants(scope),
       plans:
         Core.offered_plans(
           if(reseller?(scope), do: Core.list_reseller_plans(scope), else: Core.list_plans())
         ),
       setup_link: nil,
       saved_id: nil
     )}
  end

  defp reseller?(scope), do: scope.kind == :reseller

  defp tenants(scope),
    do: if(reseller?(scope), do: Core.list_reseller_tenants(scope), else: Core.list_tenants())

  defp create(scope, attrs, admin, actor) do
    if reseller?(scope),
      do: Core.create_reseller_tenant(scope, attrs, admin, actor),
      else: Core.create_tenant_with_admin(attrs, admin, actor)
  end

  @impl true
  def handle_params(_params, _url, %{assigns: %{live_action: action}} = socket) do
    # A directory's are made in a cell.
    if action == :new and Directory.enabled?(),
      do: {:noreply, push_navigate(socket, to: new_in_cell(socket.assigns.current_scope))},
      else: {:noreply, apply_action(socket, action)}
  end

  defp new_in_cell(%{kind: :reseller}), do: ~p"/reseller/cells/companies/new"
  defp new_in_cell(_), do: ~p"/platform/cells/companies/new"

  defp apply_action(socket, :index), do: assign(socket, page_title: gettext("Organizations"))

  defp apply_action(socket, :new) do
    s = Core.platform_settings()
    start = %{"locale" => s.default_locale, "timezone" => s.default_timezone}

    assign(socket,
      page_title: gettext("New organization"),
      country?: Core.number_rule(%Core.Scope{kind: :platform}).country_code != nil,
      form: to_form(start, as: :tenant)
    )
  end

  @impl true
  def handle_event("save", %{"tenant" => params}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    tenant_attrs = Map.take(params, ~w(name slug timezone locale plan_id))

    admin_attrs = %{
      "name" => params["admin_name"],
      "email" => params["admin_email"],
      "locale" => params["locale"]
    }

    case create(scope, tenant_attrs, admin_attrs, actor) do
      {:ok, %{tenant: tenant, admin: admin}} ->
        tenants = tenants(scope)
        url = QPBX.Web.setup_url(admin, Core.setup_token(admin))
        {:ok, _job} = QPBX.Notify.deliver_setup_link(admin, url)

        {:noreply,
         socket
         |> put_flash(
           :info,
           gettext("Organization %{name} created. A setup link was emailed to %{email}.",
             name: tenant.name,
             email: admin.email
           )
         )
         |> assign(
           tenants: tenants,
           setup_link: %{email: admin.email, url: url},
           saved_id: tenant.id
         )
         |> push_patch(to: socket.assigns.base)}

      {:error, step, cs} ->
        errors = Enum.map(cs.errors, fn {field, error} -> {error_key(step, field), error} end)

        {:noreply,
         assign(socket, form: to_form(params, as: :tenant, errors: errors, action: :validate))}
    end
  end

  # The form mixes tenant and admin fields; admin ones carry an admin_ prefix.
  defp error_key(:tenant, field), do: field
  defp error_key(:admin, :email), do: :admin_email
  defp error_key(:admin, :name), do: :admin_name
  defp error_key(:admin, field), do: field

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {if @live_action == :new, do: gettext("New organization"), else: gettext("Organizations")}
        <:subtitle>
          {if @live_action == :new,
            do: gettext("An organization on this platform, with its own SIP domain, plan and admin."),
            else: ngettext("1 organization", "%{count} organizations", length(@tenants))}
        </:subtitle>
        <:actions>
          <.button
            :if={@live_action == :index}
            navigate={@base <> "/new"}
            variant="primary"
            id="new-tenant"
          >
            <.icon name="hero-plus" class="size-4" /> {gettext("New organization")}
          </.button>
          <.link
            :if={@live_action == :new}
            navigate={@base}
            class="btn btn-ghost btn-sm"
          >
            {gettext("All organizations")}
          </.link>
        </:actions>
      </.header>

      <.setup_link link={@setup_link} />

      <.form :if={@live_action == :new} for={@form} id="tenant-form" phx-submit="save">
        <p :if={@plans == []} class="alert alert-warning mb-4">
          {if @reseller?,
            do: gettext("You have no plans to offer yet: ask your provider."),
            else: gettext("Create a plan first.")}
          <.link :if={!@reseller?} navigate={~p"/platform/plans"} class="link">
            {gettext("Plans")}
          </.link>
        </p>
        <p :if={!@country?} id="no-country" class="alert alert-warning mb-4">
          {gettext("Set the number format first.")}
          <.link :if={!@reseller?} navigate={~p"/platform/numbering"} class="link">
            {gettext("Numbering")}
          </.link>
        </p>
        <div class="divide-y divide-base-300">
          <.section title={gettext("Organization")} icon="hero-building-office-2">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input field={@form[:name]} label={gettext("Organization name")} required />
              <div>
                <.input field={@form[:slug]} label={gettext("SIP domain name")} dir="ltr" required />
                <p class="text-xs text-muted -mt-1 mb-2" dir="ltr">
                  &lt;name&gt;.{QPBX.Core.sip_base_domain()}
                </p>
              </div>
              <.input
                field={@form[:plan_id]}
                type="select"
                label={gettext("Plan")}
                options={Enum.map(@plans, &{&1.name, &1.id})}
                required
              />
              <.input field={@form[:timezone]} label={gettext("Time zone")} dir="ltr" required />
              <.input
                field={@form[:locale]}
                type="select"
                label={gettext("Language")}
                options={QPBX.Web.Locale.options()}
              />
            </div>
          </.section>
          <.section
            title={gettext("First organization admin")}
            icon="hero-user-plus"
            hint={gettext("They get an email with a link to choose a password and set up 2FA.")}
          >
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input field={@form[:admin_name]} label={gettext("Name")} required />
              <.input
                field={@form[:admin_email]}
                type="email"
                label={gettext("Email")}
                dir="ltr"
                required
              />
            </div>
          </.section>
        </div>
        <.form_actions>
          <.button variant="primary" phx-disable-with={gettext("Saving...")}>
            {gettext("Create organization")}
          </.button>
        </.form_actions>
      </.form>

      <.live_component
        :if={@live_action == :index}
        module={PagedTable}
        id="tenants"
        rows={@tenants}
        search={&(&1.name <> " " <> &1.sip_domain)}
        placeholder={gettext("Search by name or domain")}
        focus={@saved_id}
        row_click={&JS.navigate("#{@base}/#{&1.id}")}
      >
        <:col :let={t} label={gettext("Organization")}>
          <div class="flex items-center gap-3">
            <.avatar name={t.name} />
            <div class="min-w-0">
              <.link
                navigate={"#{@base}/#{t.id}"}
                class="font-semibold hover:underline"
                id={"tenant-#{t.id}"}
              >
                {t.name}
              </.link>
              <span class="block text-xs text-muted truncate" dir="ltr">{t.sip_domain}</span>
              <TenantParts.moving tenant={t} />
            </div>
          </div>
        </:col>
        <:col :let={t} label={gettext("Plan")}>
          <.chip>{t.plan.name}</.chip>
        </:col>
        <:col :let={t} :if={!@reseller?} label={gettext("Reseller")}>
          <.link
            :if={t.reseller}
            navigate={~p"/platform/resellers/#{t.reseller.id}"}
            class="hover:underline"
          >
            {t.reseller.name}
          </.link>
        </:col>
        <:col :let={t} label={gettext("Language")}>{QPBX.Web.Locale.name(t.locale)}</:col>
        <:col :let={t} label={gettext("Since")}>
          <span class="text-muted">{local_time(t.inserted_at, nil, :date)}</span>
        </:col>
      </.live_component>
    </Layouts.app>
    """
  end
end
