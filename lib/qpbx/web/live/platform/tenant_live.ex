defmodule QPBX.Web.Platform.TenantLive do
  @moduledoc """
  Platform admin: one tenant. Its name, plan, reseller, time zone and language; limit overrides (empty:
  the plan's value); its users, with a new setup link or sign out everywhere for each; another
  tenant admin; deleting it (its slug typed to confirm; `QPBX.Telephony.delete_tenant/2`).
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.TenantCertificate
  alias QPBX.Core.User
  alias QPBX.Web.Platform.PlansLive
  alias QPBX.Web.TenantParts

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        {:ok,
         socket
         |> assign(
           resellers: for({r, _} <- Core.list_resellers(), do: {r.name, r.id}),
           setup_link: nil,
           admin_form: to_form(%{}, as: :admin)
         )
         |> load(Core.get_tenant!(id))
         |> unless_moving(["delete"])}

      :error ->
        {:ok, push_navigate(socket, to: ~p"/platform/tenants")}
    end
  end

  defp load(socket, tenant) do
    assign(socket,
      page_title: tenant.name,
      tenant: tenant,
      plans: Enum.uniq_by([tenant.plan | Core.offered_plans(Core.list_plans())], & &1.id),
      suspended?: Core.suspended?(tenant),
      certificate: TenantCertificate.state(tenant.sip_domain),
      classes: Core.list_destination_classes(),
      form: TenantParts.tenant_form(Core.change_tenant(tenant)),
      users: Core.list_users(%Core.Scope{kind: :platform}, tenant)
    )
  end

  @impl true
  def handle_event("save", %{"tenant" => params}, socket) do
    attrs =
      params
      |> Map.take(
        ~w(name plan_id reseller_id custom_domain timezone locale voice_language date_format clock)
      )
      |> Map.put("limit_overrides", TenantParts.overrides(params))
      |> Map.put(
        "usage_thresholds",
        PlansLive.parse_percents(params["usage_thresholds"])
      )

    case Core.update_tenant(socket.assigns.tenant, attrs, socket.assigns.current_account) do
      {:ok, tenant} ->
        {:noreply,
         socket |> put_flash(:info, gettext("Saved.")) |> load(Core.get_tenant!(tenant.id))}

      {:error, cs} ->
        {:noreply, assign(socket, form: TenantParts.tenant_form(Map.put(cs, :action, :validate)))}
    end
  end

  def handle_event("add_admin", %{"admin" => params}, socket) do
    %{tenant: tenant, current_account: actor} = socket.assigns
    attrs = params |> Map.take(~w(name email)) |> Map.put("locale", tenant.locale)

    case Core.create_user(tenant, attrs, "tenant_admin", actor) do
      {:ok, user} ->
        {:noreply,
         socket
         |> setup_link_sent(user, actor)
         |> assign(admin_form: to_form(%{}, as: :admin))
         |> load(tenant)}

      {:error, cs} ->
        {:noreply, assign(socket, admin_form: to_form(cs, as: :admin, action: :validate))}
    end
  end

  def handle_event("setup_link", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.users, &(&1.id == id)) do
      nil ->
        {:noreply, socket}

      user ->
        {:noreply, setup_link_sent(socket, user, socket.assigns.current_account)}
    end
  end

  def handle_event("reset_2fa", %{"id" => id}, socket) do
    with %User{} = user <- Enum.find(socket.assigns.users, &(&1.id == id)),
         {:ok, _} <- Core.reset_totp(user, socket.assigns.current_account) do
      {:noreply,
       socket
       |> put_flash(
         :info,
         gettext("2FA of %{email} cleared: they set it up again at their next sign-in.",
           email: user.email
         )
       )
       |> assign(users: Core.list_users(%Core.Scope{kind: :platform}, socket.assigns.tenant))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("sign_out", %{"id" => id}, socket) do
    with %User{} = user <- Enum.find(socket.assigns.users, &(&1.id == id)),
         {:ok, n} <- Core.revoke_sessions(user, socket.assigns.current_account) do
      {:noreply, put_flash(socket, :info, gettext("Signed out of %{count} sessions.", count: n))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event(action, _, socket) when action in ~w(suspend resume) do
    %{tenant: t, current_account: actor} = socket.assigns
    {:ok, _} = apply(Core, String.to_existing_atom(action), [t, actor])
    {:noreply, load(socket, Core.get_tenant!(t.id))}
  end

  def handle_event("delete", %{"delete" => %{"confirm" => typed}}, socket) do
    {:noreply, TenantParts.delete(socket, typed, ~p"/platform/tenants")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <header class="flex flex-wrap items-center justify-between gap-3 pb-2">
        <TenantParts.title tenant={@tenant} suspended?={@suspended?}>
          <span aria-hidden="true">·</span>
          <span>{ngettext("1 user", "%{count} users", length(@users))}</span>
        </TenantParts.title>
        <div class="flex flex-wrap gap-2">
          <TenantParts.suspend_button tenant={@tenant} />
          <.link
            navigate={~p"/platform/tenants/#{@tenant.id}/number-format"}
            class="btn btn-ghost btn-sm"
            id="tenant-number-format"
          >
            <.icon name="hero-hashtag" class="size-4" /> {gettext("Number format")}
          </.link>
          <.link
            navigate={~p"/platform/tenants/#{@tenant.id}/import"}
            class="btn btn-ghost btn-sm"
            id="import-link"
          >
            <.icon name="hero-arrow-down-tray" class="size-4" /> {gettext(
              "Import from FreePBX, FusionPBX or 3CX"
            )}
          </.link>
          <.link navigate={~p"/platform/tenants"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext(
              "All organizations"
            )}
          </.link>
        </div>
      </header>
      <TenantParts.moving_note tenant={@tenant} />

      <p
        :if={match?({:waiting, _}, @certificate)}
        id="certificate-waiting"
        class="alert alert-warning mb-4"
      >
        {gettext(
          "No certificate yet: %{reason}. Point the name at this server in DNS; it is checked every 5 minutes and the certificate is issued once it points here.",
          reason: elem(@certificate, 1)
        )}
      </p>
      <p
        :if={match?({:failed, _}, @certificate)}
        id="certificate-failed"
        class="alert alert-warning mb-4"
      >
        {gettext(
          "Let's Encrypt refused this organization's certificate (%{reason}). It is tried again within the hour.",
          reason: elem(@certificate, 1)
        )}
      </p>

      <.setup_link link={@setup_link} />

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
              <.input
                field={@form[:reseller_id]}
                type="select"
                label={gettext("Reseller")}
                prompt={gettext("None: the platform's own")}
                options={@resellers}
              />
              <.input field={@form[:custom_domain]} label={gettext("Its own domain")} dir="ltr" />
              <TenantParts.region form={@form} />
            </div>
          </.section>

          <.section
            title={gettext("Usage alerts")}
            icon="hero-bell-alert"
            hint={gettext("Percentages of the monthly outbound minutes. Empty: the plan's.")}
          >
            <div class="max-w-md">
              <.input
                name="tenant[usage_thresholds]"
                id="tenant_usage_thresholds"
                value={
                  PlansLive.percents_text(Ecto.Changeset.get_field(@form.source, :usage_thresholds))
                }
                label={gettext("Usage alerts at (%); empty: the plan's")}
                placeholder={PlansLive.percents_text(@tenant.plan && @tenant.plan.usage_thresholds)}
                dir="ltr"
                errors={Enum.map(@form[:usage_thresholds].errors, &translate_error/1)}
              />
            </div>
          </.section>

          <TenantParts.limits form={@form} plan={@tenant.plan} classes={@classes} />
        </div>
        <.form_actions>
          <.button variant="primary">{gettext("Save")}</.button>
        </.form_actions>
      </.form>

      <h2>{gettext("Users")}</h2>
      <.table id="tenant-users" rows={@users} row_id={&"user-#{&1.id}"}>
        <:col :let={u} label={gettext("Name")}>
          <span class="font-medium">{u.name}</span>
          <span class="block text-xs text-muted" dir="ltr">{u.email}</span>
        </:col>
        <:col :let={u} label={gettext("Role")}>
          <.chip tone={if User.role(u) == "tenant_admin", do: :brand, else: :plain}>
            {role_label(User.role(u))}
          </.chip>
        </:col>
        <:action :let={u}>
          <.link
            :if={Core.two_factor?(u)}
            phx-click="reset_2fa"
            phx-value-id={u.id}
            id={"reset-2fa-#{u.id}"}
            class="btn btn-ghost btn-xs"
            title={gettext("Reset 2FA")}
            data-confirm={
              gettext(
                "Clear the 2FA of %{email}? They set it up again at their next sign-in, and their sessions end.",
                email: u.email
              )
            }
          >
            <.icon name="hero-device-phone-mobile" class="size-4" /> {gettext("Reset 2FA")}
          </.link>
        </:action>
        <:action :let={u}>
          <.link
            phx-click="setup_link"
            phx-value-id={u.id}
            id={"setup-link-#{u.id}"}
            class="btn btn-ghost btn-xs"
            data-confirm={
              gettext(
                "Send %{email} a new setup link? It lets them choose a new password and authenticator.",
                email: u.email
              )
            }
          >
            <.icon name="hero-envelope" class="size-4" /> {gettext("New setup link")}
          </.link>
        </:action>
        <:action :let={u}>
          <.link
            phx-click="sign_out"
            phx-value-id={u.id}
            id={"sign-out-#{u.id}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Sign %{email} out everywhere?", email: u.email)}
          >
            <.icon name="hero-arrow-right-start-on-rectangle" class="size-4 rtl:rotate-180" />
            {gettext("Sign out everywhere")}
          </.link>
        </:action>
      </.table>

      <.form for={@admin_form} id="tenant-admin-form" phx-submit="add_admin">
        <.section
          title={gettext("Add an organization admin")}
          icon="hero-user-plus"
          hint={gettext("They get an email with a link to choose a password and set up 2FA.")}
        >
          <div class="grid sm:grid-cols-[1fr_1fr_auto] gap-x-4 items-end">
            <.input field={@admin_form[:name]} label={gettext("Name")} required />
            <.input
              field={@admin_form[:email]}
              type="email"
              label={gettext("Email")}
              dir="ltr"
              required
            />
            <.button variant="primary" class="mb-2">{gettext("Add")}</.button>
          </div>
        </.section>
      </.form>

      <TenantParts.delete_form tenant={@tenant} />
    </Layouts.app>
    """
  end

  defp role_label("tenant_admin"), do: gettext("Organization admin")
  defp role_label(_), do: gettext("Organization user")
end
