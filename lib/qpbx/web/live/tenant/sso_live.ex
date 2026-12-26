defmodule QPBX.Web.Tenant.SsoLive do
  @moduledoc """
  Organization admin: single sign-on (`/app/single-sign-on`, #92): the OpenID Connect provider,
  who may come in and with which role, and the address to register there. Saving reads the
  provider's endpoints. Only the company's own admins, not its reseller's.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Integrations}
  alias QPBX.Core.User
  alias QPBX.Web.SsoController

  @impl true
  def mount(_params, _session, socket) do
    %{current_scope: scope, current_account: me} = socket.assigns
    tenant = Core.get_tenant(scope.tenant_id)

    {:ok,
     socket
     |> assign(
       page_title: gettext("Single sign-on"),
       allowed: is_struct(me, User),
       callback: SsoController.callback_url(tenant),
       link: Core.portal_url(tenant) <> ~p"/sso/#{tenant.slug}",
       scim: Core.portal_url(tenant) <> "/scim/v2",
       token: nil
     )
     |> load()}
  end

  defp load(socket) do
    s = Core.sso_settings(socket.assigns.current_scope)
    assign(socket, settings: s, form: to_form(Core.change_sso(s), as: :sso, action: nil))
  end

  @impl true
  def handle_event("save", %{"sso" => p}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    cs = %{Core.change_sso(socket.assigns.settings, p) | action: :update}

    with %{valid?: true} <- cs,
         {:ok, found} <- Integrations.oidc_discover(Ecto.Changeset.get_field(cs, :issuer)),
         {:ok, _} <- Core.put_sso(scope, cs, found, actor) do
      {:noreply,
       socket
       |> put_flash(:info, gettext("Saved. Try the sign-in link in a private window."))
       |> load()}
    else
      %Ecto.Changeset{} = cs ->
        {:noreply, assign(socket, form: to_form(cs, as: :sso))}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: to_form(cs, as: :sso))}

      {:error, reason} ->
        {:noreply,
         socket |> assign(form: to_form(cs, as: :sso)) |> put_flash(:error, problem(reason))}
    end
  end

  def handle_event("remove", _, socket) do
    case Core.delete_sso(socket.assigns.current_scope, socket.assigns.current_account) do
      {:error, :not_allowed} ->
        {:noreply, put_flash(socket, :error, problem(:not_allowed))}

      _ ->
        {:noreply, socket |> put_flash(:info, gettext("Single sign-on is off.")) |> load()}
    end
  end

  def handle_event("new_token", _, socket) do
    case Core.new_scim_token(socket.assigns.current_scope, socket.assigns.current_account) do
      {:ok, token} ->
        {:noreply, socket |> assign(token: token) |> load()}

      {:error, %Ecto.Changeset{errors: [{_, error} | _]}} ->
        {:noreply, put_flash(socket, :error, translate_error(error))}

      _ ->
        {:noreply, put_flash(socket, :error, problem(:not_allowed))}
    end
  end

  def handle_event("revoke_token", _, socket) do
    case Core.revoke_scim_token(socket.assigns.current_scope, socket.assigns.current_account) do
      {:ok, _} ->
        flash = gettext("Directory sync is off.")
        {:noreply, socket |> assign(token: nil) |> put_flash(:info, flash) |> load()}

      _ ->
        {:noreply, put_flash(socket, :error, problem(:not_allowed))}
    end
  end

  defp problem(:not_allowed),
    do: gettext("Only the organization's own admins can change single sign-on.")

  defp problem(:issuer_mismatch),
    do: gettext("The provider names itself differently. Check the issuer address.")

  defp problem(:not_oidc),
    do: gettext("There is no OpenID Connect provider at the issuer address.")

  defp problem(_),
    do: gettext("The provider did not answer at the issuer address. It must be public and HTTPS.")

  defp text(value) when is_list(value), do: Enum.join(value, "\n")
  defp text(value), do: value

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Single sign-on")}
        <:subtitle>
          {gettext(
            "Your people sign in with their work account: Microsoft Entra ID, ADFS, Google, Okta, Keycloak or any OpenID Connect provider. It also does the two-factor check."
          )}
        </:subtitle>
      </.header>

      <p
        :if={!@allowed}
        id="sso-not-allowed"
        class="rounded-[10px] bg-warm-pale text-warm-ink p-3 text-sm mb-4"
      >
        {gettext("Only the organization's own admins can change single sign-on.")}
      </p>

      <.form for={@form} id="sso-form" phx-submit="save">
        <fieldset disabled={!@allowed}>
          <.section
            title={gettext("Provider")}
            icon="hero-finger-print"
            hint={gettext("Register Q-PBX there as a web application, then copy its details here.")}
          >
            <p class="text-sm mb-2" id="sso-state">
              <%= if @settings.issuer do %>
                <.icon name="hero-check-circle" class="size-4 text-success" />
                {gettext("On. Give your people this sign-in link:")}
                <a href={@link} id="sso-link" class="link break-all block" dir="ltr">{@link}</a>
              <% else %>
                {gettext("Off.")}
              <% end %>
            </p>
            <p class="text-sm mb-4">
              {gettext("Redirect address to register at the provider:")}
              <code id="sso-callback" class="font-mono break-all block" dir="ltr">{@callback}</code>
              <span class="block text-xs text-muted">
                {gettext("It changes when your portal gets its own domain.")}
              </span>
            </p>
            <.input
              field={@form[:issuer]}
              label={gettext("Issuer address")}
              placeholder="https://login.microsoftonline.com/<tenant id>/v2.0"
              dir="ltr"
              required
            />
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input
                field={@form[:client_id]}
                label={gettext("Client ID")}
                autocomplete="off"
                dir="ltr"
                required
              />
              <.input
                field={@form[:client_secret]}
                type="password"
                value=""
                label={
                  if @settings.client_secret,
                    do: gettext("Client secret (saved; type to replace)"),
                    else: gettext("Client secret")
                }
                autocomplete="new-password"
                dir="ltr"
              />
            </div>
          </.section>

          <.section title={gettext("Who may sign in")} icon="hero-users">
            <.input
              field={@form[:email_domains]}
              type="textarea"
              value={text(@form[:email_domains].value)}
              label={gettext("Email domains, one a line")}
              placeholder="example.com"
              dir="ltr"
            />
            <.input
              field={@form[:create_users]}
              type="checkbox"
              label={gettext("Create an account at the first sign-in")}
            />
            <.input
              field={@form[:required]}
              type="checkbox"
              label={
                gettext("Users sign in this way only (admins keep their password, as a way back in)")
              }
            />
          </.section>

          <.section
            title={gettext("Roles from groups")}
            icon="hero-user-group"
            hint={
              gettext(
                "Optional. Names as the provider sends them, one a line; Entra ID sends each group's object ID."
              )
            }
          >
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input
                field={@form[:admin_groups]}
                type="textarea"
                value={text(@form[:admin_groups].value)}
                label={gettext("Groups of organization admins (empty: roles are set here)")}
                dir="ltr"
              />
              <.input
                field={@form[:user_groups]}
                type="textarea"
                value={text(@form[:user_groups].value)}
                label={gettext("Groups of organization users (empty: everyone)")}
                dir="ltr"
              />
              <.input field={@form[:groups_claim]} label={gettext("Groups claim")} dir="ltr" />
            </div>
          </.section>
        </fieldset>

        <.form_actions :if={@allowed}>
          <.button variant="primary" id="save-sso" phx-disable-with={gettext("Checking...")}>
            {gettext("Save")}
          </.button>
          <.button
            :if={@settings.issuer}
            type="button"
            phx-click="remove"
            id="remove-sso"
            class="btn btn-ghost text-error"
            data-confirm={
              gettext(
                "Turn single sign-on off? People without a password need a setup link to sign in."
              )
            }
          >
            {gettext("Turn off")}
          </.button>
        </.form_actions>
      </.form>

      <div :if={@settings.issuer} class="card bg-base-100 p-5 mt-6">
        <.section
          title={gettext("Directory sync (SCIM)")}
          icon="hero-arrow-path"
          hint={
            gettext(
              "Your directory adds, changes and disables users here by itself. Someone disabled there is signed out at once."
            )
          }
        >
          <p class="text-sm mb-2" id="scim-state">
            <%= cond do %>
              <% is_nil(@settings.scim_token_hash) -> %>
                {gettext("Off.")}
              <% @settings.scim_last_used_at -> %>
                <.icon name="hero-check-circle" class="size-4 text-success" />
                {gettext("On. Last request:")} {local_time(@settings.scim_last_used_at, nil)}
              <% true -> %>
                {gettext("On. Your directory has not called yet.")}
            <% end %>
          </p>
          <p class="text-sm mb-4">
            {gettext("Tenant URL (base address) for your directory:")}
            <code id="scim-url" class="font-mono break-all block" dir="ltr">{@scim}</code>
          </p>
          <div :if={@token} id="scim-token" role="status" class="rounded-[10px] bg-warm-pale p-3 mb-4">
            <p class="text-sm text-warm-ink mb-1">
              {gettext("The token, shown only now. Copy it to your directory:")}
            </p>
            <code id="scim-token-value" class="font-mono break-all block select-all" dir="ltr">
              {@token}
            </code>
          </div>
          <div :if={@allowed} class="flex flex-wrap gap-2">
            <.button
              type="button"
              phx-click="new_token"
              id="new-scim-token"
              data-confirm={
                @settings.scim_token_hash &&
                  gettext("Make a new token? The one your directory uses now stops working.")
              }
            >
              {if @settings.scim_token_hash, do: gettext("New token"), else: gettext("Turn on")}
            </.button>
            <.button
              :if={@settings.scim_token_hash}
              type="button"
              phx-click="revoke_token"
              id="revoke-scim-token"
              class="btn btn-ghost text-error"
              data-confirm={gettext("Turn directory sync off? The users stay as they are.")}
            >
              {gettext("Turn off")}
            </.button>
          </div>
        </.section>
      </div>
    </Layouts.app>
    """
  end
end
