defmodule QPBX.Web.Platform.TenantLive do
  @moduledoc """
  Platform admin: one tenant. Its name, plan, reseller, time zone and language; limit overrides (empty:
  the plan's value); its users, with a new setup link or sign out everywhere for each; another
  tenant admin; deleting it (its slug typed to confirm; `QPBX.Telephony.delete_tenant/2`).
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.{Plan, User}
  alias QPBX.Web.Health.TenantCertificate
  alias QPBX.Web.PlanFields
  alias QPBX.Web.Platform.PlansLive

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        {:ok,
         socket
         |> assign(
           plans: Core.list_plans(),
           resellers: for({r, _} <- Core.list_resellers(), do: {r.name, r.id}),
           setup_link: nil,
           admin_form: to_form(%{}, as: :admin)
         )
         |> load(Core.get_tenant!(id))}

      :error ->
        {:ok, push_navigate(socket, to: ~p"/platform/tenants")}
    end
  end

  defp load(socket, tenant) do
    assign(socket,
      page_title: tenant.name,
      tenant: tenant,
      suspended?: Core.suspended?(tenant),
      certificate: TenantCertificate.state(tenant.sip_domain),
      classes: Core.list_destination_classes(),
      form: tenant_form(Core.change_tenant(tenant)),
      users: Core.list_users(%Core.Scope{kind: :platform}, tenant)
    )
  end

  # Overrides show as one field per limit (override_<limit>); empty means "the plan's".
  defp tenant_form(cs) do
    overrides = Ecto.Changeset.get_field(cs, :limit_overrides) || %{}
    form = to_form(cs, as: :tenant)

    extra =
      for l <- limit_names(),
          into: %{},
          do: {"override_#{l}", to_string(overrides[l] || "")}

    Map.update!(form, :params, &Map.merge(extra, &1))
  end

  defp limit_names, do: Enum.map(Plan.limits(), &to_string/1) ++ Plan.class_limits()

  @impl true
  def handle_event("save", %{"tenant" => params}, socket) do
    overrides = PlanFields.typed(Map.new(limit_names(), &{&1, params["override_#{&1}"]}))

    attrs =
      params
      |> Map.take(~w(name plan_id reseller_id timezone locale voice_language date_format clock))
      |> Map.put("limit_overrides", overrides)
      |> Map.put(
        "usage_thresholds",
        PlansLive.parse_percents(params["usage_thresholds"])
      )

    case Core.update_tenant(socket.assigns.tenant, attrs, socket.assigns.current_account) do
      {:ok, tenant} ->
        {:noreply,
         socket |> put_flash(:info, gettext("Saved.")) |> load(Core.get_tenant!(tenant.id))}

      {:error, cs} ->
        {:noreply, assign(socket, form: tenant_form(Map.put(cs, :action, :validate)))}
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
    tenant = socket.assigns.tenant

    if String.trim(typed) == tenant.slug do
      case QPBX.Telephony.delete_tenant(tenant, socket.assigns.current_account) do
        {:ok, _, %{files: n}} ->
          {:noreply,
           socket
           |> put_flash(
             :info,
             gettext("%{name} deleted, with %{count} stored files.", name: tenant.name, count: n)
           )
           |> push_navigate(to: ~p"/platform/tenants")}

        {:error, _} ->
          {:noreply,
           put_flash(socket, :error, gettext("%{name} could not be deleted.", name: tenant.name))}
      end
    else
      {:noreply,
       put_flash(socket, :error, gettext("Type %{slug} exactly to delete.", slug: tenant.slug))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <header class="flex flex-wrap items-center justify-between gap-3 pb-2">
        <div class="flex items-center gap-3 min-w-0">
          <.avatar name={@tenant.name} size={:lg} />
          <div class="min-w-0">
            <h1 class="text-2xl font-semibold leading-tight tracking-tight truncate">
              {@tenant.name}
            </h1>
            <p class="mt-1 flex flex-wrap items-center gap-x-2 text-sm text-muted">
              <span dir="ltr">{@tenant.sip_domain}</span>
              <span aria-hidden="true">·</span>
              <span>{@tenant.plan && @tenant.plan.name}</span>
              <span aria-hidden="true">·</span>
              <span>{ngettext("1 user", "%{count} users", length(@users))}</span>
              <.chip :if={@suspended?} tone={:danger} id="tenant-suspended">
                {if @tenant.suspended_at,
                  do: gettext("Suspended"),
                  else: gettext("Suspended with its reseller")}
              </.chip>
            </p>
          </div>
        </div>
        <div class="flex flex-wrap gap-2">
          <button
            type="button"
            class="btn btn-ghost btn-sm"
            id="tenant-suspend"
            phx-click={if @tenant.suspended_at, do: "resume", else: "suspend"}
            data-confirm={
              !@tenant.suspended_at &&
                gettext(
                  "Suspend this organization? It cannot sign in or call, except emergency calls."
                )
            }
          >
            <.icon name={if @tenant.suspended_at, do: "hero-play", else: "hero-pause"} class="size-4" />
            {if @tenant.suspended_at, do: gettext("Resume"), else: gettext("Suspend")}
          </button>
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
              "Import from FreePBX or FusionPBX"
            )}
          </.link>
          <.link navigate={~p"/platform/tenants"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext(
              "All organizations"
            )}
          </.link>
        </div>
      </header>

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
              <.input field={@form[:timezone]} label={gettext("Time zone")} dir="ltr" />
              <.input
                field={@form[:locale]}
                type="select"
                label={gettext("Language")}
                options={Enum.map(Application.fetch_env!(:qpbx, :locales), &{&1.name, &1.code})}
              />
              <.input
                field={@form[:voice_language]}
                type="select"
                label={gettext("Voice language (what callers hear)")}
                prompt={gettext("Same as the language")}
                options={
                  Enum.map(Application.fetch_env!(:qpbx, :voice_languages), &{&1.name, &1.code})
                }
              />
              <.input
                field={@form[:date_format]}
                type="select"
                label={gettext("Dates")}
                prompt={gettext("As the platform's")}
                options={date_formats()}
              />
              <.input
                field={@form[:clock]}
                type="select"
                label={gettext("Clock")}
                prompt={gettext("As the platform's")}
                options={clocks()}
              />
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

          <p
            :for={{_k, msg} <- Keyword.take(@form.errors, [:limit_overrides])}
            class="text-error text-sm pt-5"
          >
            {translate_error(msg)}
          </p>
          <PlanFields.limits
            classes={@classes}
            hint={
              gettext(
                "Leave a field empty to use the plan's value (shown as the hint). 0 means none allowed."
              )
            }
            input={
              fn l ->
                %{
                  name: "tenant[override_#{l}]",
                  id: "override_#{l}",
                  value: @form.params["override_#{l}"],
                  placeholder: plan_value(@tenant.plan, l)
                }
              end
            }
          />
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

      <.form for={%{}} as={:delete} id="tenant-delete-form" phx-submit="delete">
        <.section
          title={gettext("Delete this organization")}
          icon="hero-trash"
          hint={
            gettext(
              "Removes its users, extensions, settings, recordings, voicemail and faxes for good. Its numbers go back to the platform, unassigned. Type %{slug} to confirm.",
              slug: @tenant.slug
            )
          }
        >
          <div class="grid sm:grid-cols-[1fr_auto] gap-x-4 items-end">
            <.input
              name="delete[confirm]"
              value=""
              label={gettext("Organization address name")}
              dir="ltr"
              autocomplete="off"
            />
            <button type="submit" class="btn btn-error mb-2" id="tenant-delete">
              {gettext("Delete for good")}
            </button>
          </div>
        </.section>
      </.form>
    </Layouts.app>
    """
  end

  defp plan_value(nil, _), do: gettext("Unlimited")
  defp plan_value(plan, l), do: to_string(Map.get(plan, l) || gettext("Unlimited"))

  defp role_label("tenant_admin"), do: gettext("Organization admin")
  defp role_label(_), do: gettext("Organization user")
end
