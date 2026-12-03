defmodule QPBX.Web.Tenant.MobilePushLive do
  @moduledoc """
  Tenant admin: waking a mobile app (Meow) for incoming calls (`/app/mobile-push`), as the
  FreePBX Meow Push module's page: the company's relay token (made in the licence portal for its
  SIP domain; write-only, shown by its first 8 characters), how long a call waits for the phone,
  ringing while it waits, a check with the gateway, and the extensions to wake (also a switch
  on each extension's page). Shown only when the installation has a push provider.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.PushSettings

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: gettext("Mobile app"),
       enabled: QPBX.Notify.push_enabled?(),
       domain: Core.get_tenant(socket.assigns.current_scope.tenant_id).sip_domain,
       check: nil
     )
     |> load()}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope
    s = Core.push_settings(scope)

    assign(socket,
      settings: s,
      host: Core.PlatformSettings.push_host(Core.platform_settings()),
      form: to_form(Core.change_push_settings(s), as: :push),
      extensions: Core.list_extensions(scope)
    )
  end

  @impl true
  def handle_event("validate", %{"push" => p}, socket) do
    cs = socket.assigns.settings |> Core.change_push_settings(p) |> Map.put(:action, :validate)
    {:noreply, assign(socket, form: to_form(cs, as: :push))}
  end

  def handle_event("save", %{"push" => p}, socket), do: save(socket, p)

  def handle_event("remove_token", _, socket), do: save(socket, %{"push_token" => nil})

  def handle_event("check", _, socket),
    do:
      {:noreply,
       assign(socket, check: QPBX.Notify.push_test(socket.assigns.current_scope.tenant_id))}

  def handle_event("switch", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    ext = Core.get_extension!(scope, id)
    {:ok, _} = Core.update_extension(scope, ext, %{push_wake: !ext.push_wake}, actor)
    {:noreply, load(socket)}
  end

  defp save(socket, attrs) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Core.put_push_settings(scope, attrs, actor) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Saved. It applies to the next call."))
         |> assign(check: nil)
         |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :update), as: :push))}
    end
  end

  # A token saved for another gateway is not sent anywhere.
  defp token_state(%PushSettings{push_token: nil}, _host), do: :none
  defp token_state(%PushSettings{push_token_host: h}, host) when h == host, do: :ok
  defp token_state(_, _), do: :other_gateway

  defp reason(:off), do: gettext("push is off on this server")
  defp reason(:no_token), do: gettext("no token is saved for this gateway")
  defp reason(text) when is_binary(text), do: text

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      locale={@locale}
      current_account={@current_account}
      unread={assigns[:unread]}
      idle_timeout={@idle_timeout}
    >
      <.header>
        {gettext("Mobile app")}
        <:subtitle>
          {gettext(
            "Rings the Meow app on a phone even when it is closed: a push wakes it, the call waits for it to register, then rings it. Calls out are not affected."
          )}
        </:subtitle>
      </.header>

      <p
        :if={!@enabled}
        id="push-off"
        class="rounded-[10px] bg-warm-pale text-warm-ink p-3 text-sm mb-4"
      >
        {gettext("Push is off on this server: ask your provider to switch it on.")}
      </p>

      <.form for={@form} id="push-form" phx-change="validate" phx-submit="save">
        <.section
          title={gettext("Push token")}
          icon="hero-key"
          hint={
            gettext(
              "Make a PBX token in the Meow licence portal (Phone push) for this company's SIP domain %{domain}, and paste it here. It is never shown again.",
              domain: "\u2068" <> @domain <> "\u2069"
            )
          }
        >
          <p class="text-sm mb-2" id="token-state">
            <%= case token_state(@settings, @host) do %>
              <% :ok -> %>
                <.icon name="hero-check-circle" class="size-4 text-success" />
                {gettext("Saved: %{prefix}…", prefix: PushSettings.prefix(@settings))}
              <% :other_gateway -> %>
                <.icon name="hero-exclamation-triangle" class="size-4 text-warm-ink" />
                {gettext("Saved for another gateway: paste it again to use it with this one.")}
              <% :none -> %>
                {gettext("No token saved.")}
            <% end %>
          </p>
          <div class="grid sm:grid-cols-[2fr_1fr] gap-x-4">
            <.input
              field={@form[:push_token]}
              type="password"
              value=""
              label={gettext("New token")}
              autocomplete="new-password"
              dir="ltr"
            />
            <.input
              field={@form[:wait_seconds]}
              type="number"
              min="3"
              max="30"
              label={gettext("Wait for the phone (seconds)")}
            />
          </div>
          <.input
            field={@form[:ringback]}
            type="checkbox"
            label={gettext("The caller hears ringing while it waits")}
          />
        </.section>
        <.form_actions>
          <.button variant="primary" id="save-push">{gettext("Save")}</.button>
          <.button
            :if={@settings.push_token}
            type="button"
            phx-click="check"
            id="check-push"
            class="btn btn-ghost"
            phx-disable-with={gettext("Checking...")}
          >
            {gettext("Check with the gateway")}
          </.button>
          <.button
            :if={@settings.push_token}
            type="button"
            phx-click="remove_token"
            id="remove-token"
            class="btn btn-ghost text-error"
            data-confirm={gettext("Remove the token? Closed apps will no longer ring.")}
          >
            {gettext("Remove the token")}
          </.button>
        </.form_actions>
        <p :if={@check == :ok} id="check-ok" class="mt-4 text-sm text-success">
          <.icon name="hero-check-circle" class="size-4" />
          {gettext("The gateway accepted the token. Nothing was pushed.")}
        </p>
        <p :if={match?({:error, _}, @check)} id="check-error" class="mt-4 text-sm text-error">
          <.icon name="hero-exclamation-triangle" class="size-4" />
          {gettext("Not accepted: %{reason}", reason: reason(elem(@check, 1)))}
        </p>
      </.form>

      <.section
        title={gettext("Extensions with the app")}
        icon="hero-device-phone-mobile"
        hint={
          gettext(
            "Switch on the extensions a phone with the app answers. One extension per phone is best; a desk phone on the same extension rings at once, the app when it has woken."
          )
        }
      >
        <ul class="divide-y divide-base-200" id="push-extensions">
          <li :for={e <- @extensions} class="flex items-center gap-3 py-2" id={"push-ext-#{e.id}"}>
            <span class="font-mono text-sm w-16">{e.number}</span>
            <span class="flex-1" dir="auto">{e.name}</span>
            <input
              type="checkbox"
              class="toggle toggle-sm"
              checked={e.push_wake}
              phx-click="switch"
              phx-value-id={e.id}
              aria-label={gettext("Wake the app for %{number}", number: e.number)}
            />
          </li>
        </ul>
      </.section>
    </Layouts.app>
    """
  end
end
