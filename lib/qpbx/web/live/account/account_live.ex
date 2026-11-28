defmodule QPBX.Web.Account.AccountLive do
  @moduledoc """
  My account (`/app/account`, `/platform/account`), for everyone signed in: name and language,
  password, two-factor authentication (a new phone, on, off where allowed), recovery codes, and
  the sessions. Credential changes ask for the current password and sign out the other
  sessions. A forgotten password is not reset here: an admin sends a setup link.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.Locale

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: gettext("My account"), totp: nil, codes: nil, confirm: nil)
     |> forms()
     |> load()}
  end

  defp load(socket),
    do: assign(socket, sessions: Core.list_my_sessions(socket.assigns.current_scope))

  defp forms(socket) do
    a = socket.assigns.current_account

    assign(socket,
      profile_form:
        to_form(%{"name" => a.name, "locale" => a.locale || socket.assigns.locale}, as: :profile),
      password_form: to_form(%{}, as: :password),
      check_form: to_form(%{}, as: :check)
    )
  end

  defp keep(socket), do: socket.assigns.current_session.id

  ## Profile

  @impl true
  def handle_event("save_profile", %{"profile" => attrs}, socket) do
    a = socket.assigns.current_account

    case Core.update_my_profile(a, Map.take(attrs, ["name", "locale"]), a) do
      {:ok, a} ->
        socket = socket |> assign(current_account: a) |> put_flash(:info, gettext("Saved."))

        # A new language: through the language switch, which remembers it for this browser.
        if a.locale && a.locale != socket.assigns.locale,
          do: {:noreply, redirect(socket, to: ~p"/locale/#{a.locale}")},
          else: {:noreply, forms(socket)}

      {:error, cs} ->
        {:noreply,
         assign(socket, profile_form: to_form(Map.put(cs, :action, :validate), as: :profile))}
    end
  end

  ## Password

  def handle_event("save_password", %{"password" => p}, socket) do
    a = socket.assigns.current_account
    attrs = Map.take(p, ["password", "password_confirmation"])

    case Core.change_my_password(a, p["current_password"] || "", attrs, keep(socket)) do
      {:ok, a} ->
        {:noreply,
         socket
         |> assign(current_account: a)
         |> put_flash(:info, gettext("Password changed. Your other sessions were signed out."))
         |> forms()
         |> load()}

      {:error, cs} ->
        # Errors show on fields that were sent: the current password is one, never echoed back.
        cs = %{cs | action: :validate, params: Map.put(cs.params || %{}, "current_password", "")}
        {:noreply, assign(socket, password_form: to_form(cs, as: :password))}
    end
  end

  ## Two-factor authentication

  def handle_event("start_totp", _params, socket),
    do:
      {:noreply,
       assign(socket,
         totp: Core.new_totp_secret(),
         codes: nil,
         confirm: nil,
         check_form: to_form(%{}, as: :check)
       )}

  # An action that needs the current password: its small form opens in its row.
  def handle_event("ask", %{"for" => what}, socket) when what in ["new_codes", "disable"],
    do: {:noreply, assign(socket, confirm: what, totp: nil, check_form: to_form(%{}, as: :check))}

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, totp: nil, confirm: nil, check_form: to_form(%{}, as: :check))}

  def handle_event("confirm_totp", %{"check" => c}, socket) do
    a = socket.assigns.current_account

    case Core.set_my_totp(
           a,
           c["current_password"] || "",
           socket.assigns.totp,
           c["code"] || "",
           keep(socket)
         ) do
      {:ok, a, codes} ->
        {:noreply,
         socket
         |> assign(current_account: a, totp: nil, codes: codes, confirm: nil)
         |> put_flash(:info, gettext("Two-factor authentication is set up on this phone."))
         |> load()}

      {:error, why} ->
        {:noreply, assign(socket, check_form: failed(c, why))}
    end
  end

  def handle_event("disable_totp", %{"check" => c}, socket) do
    a = socket.assigns.current_account

    case Core.disable_my_totp(a, c["current_password"] || "", keep(socket)) do
      {:ok, a} ->
        {:noreply,
         socket
         |> assign(current_account: a, codes: nil, confirm: nil)
         |> put_flash(:info, gettext("Two-factor authentication is off."))
         |> forms()
         |> load()}

      {:error, why} ->
        {:noreply, assign(socket, check_form: failed(c, why))}
    end
  end

  def handle_event("new_codes", %{"check" => c}, socket) do
    case Core.new_recovery_codes(socket.assigns.current_account, c["current_password"] || "") do
      {:ok, a, codes} ->
        {:noreply,
         socket
         |> assign(current_account: a, codes: codes, confirm: nil)
         |> put_flash(:info, gettext("New recovery codes. The old ones no longer work."))
         |> forms()}

      {:error, why} ->
        {:noreply, assign(socket, check_form: failed(c, why))}
    end
  end

  ## Sessions

  def handle_event("revoke", %{"id" => id}, socket) do
    account = socket.assigns.current_account
    {:ok, _} = Core.revoke_session(account, id, account)
    {:noreply, socket |> put_flash(:info, gettext("Session ended.")) |> load()}
  end

  def handle_event("revoke_others", _params, socket) do
    account = socket.assigns.current_account
    {:ok, n} = Core.revoke_sessions(account, account, except: keep(socket))

    {:noreply,
     socket
     |> put_flash(:info, gettext("Signed out of %{count} other sessions.", count: n))
     |> load()}
  end

  # The password check form again, with what went wrong (the password is never sent back).
  defp failed(c, why) do
    errors =
      case why do
        :password -> [current_password: {gettext("is not correct"), []}]
        :code -> [code: {gettext("is not valid; try the next one"), []}]
        :required -> [current_password: {gettext("administrators must keep 2FA on"), []}]
        _ -> [current_password: {gettext("could not be changed"), []}]
      end

    to_form(%{"code" => c["code"], "current_password" => ""},
      as: :check,
      errors: errors,
      action: :validate
    )
  end

  defp qr(secret, account),
    do: Core.totp_uri(account, secret) |> EQRCode.encode() |> EQRCode.svg(width: 200)

  @impl true
  # sobelow_skip ["XSS.Raw"]
  # The QR code is generated by EQRCode on the server: only rectangles, no text from anyone.
  def render(assigns) do
    assigns =
      assign(assigns,
        totp_on: Core.totp_enabled?(assigns.current_account),
        optional: Core.totp_optional?(assigns.current_account),
        left: Core.recovery_codes_left(assigns.current_account)
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      locale={@locale}
      current_account={@current_account}
      unread={assigns[:unread]}
      idle_timeout={@idle_timeout}
    >
      <.header>
        {gettext("My account")}
        <:subtitle>
          <span dir="ltr">{@current_account.email}</span>
          · {gettext("Forgot your password? An administrator sends you a new setup link.")}
        </:subtitle>
      </.header>

      <section class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 sm:p-6 divide-y divide-base-300">
        <.section title={gettext("Profile")} icon="hero-user-circle">
          <.form for={@profile_form} id="profile-form" phx-submit="save_profile">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input field={@profile_form[:name]} label={gettext("Name")} required />
              <.input
                field={@profile_form[:locale]}
                type="select"
                label={gettext("Language (the portal and your emails)")}
                options={Locale.options()}
              />
            </div>
            <.button variant="primary">{gettext("Save")}</.button>
          </.form>
        </.section>

        <.section
          title={gettext("Password")}
          icon="hero-key"
          hint={gettext("At least 12 characters. Your other sessions are signed out.")}
        >
          <.form for={@password_form} id="password-form" phx-submit="save_password">
            <div class="grid sm:grid-cols-3 gap-x-4">
              <.input
                field={@password_form[:current_password]}
                type="password"
                label={gettext("Current password")}
                autocomplete="current-password"
                value=""
                required
              />
              <.input
                field={@password_form[:password]}
                type="password"
                label={gettext("New password")}
                autocomplete="new-password"
                value=""
                required
              />
              <.input
                field={@password_form[:password_confirmation]}
                type="password"
                label={gettext("New password again")}
                autocomplete="new-password"
                value=""
                required
              />
            </div>
            <.button variant="primary">{gettext("Change password")}</.button>
          </.form>
        </.section>

        <.section title={gettext("Two-factor authentication")} icon="hero-shield-check">
          <div class="rounded-[10px] border border-hairline divide-y divide-base-300" id="totp-rows">
            <%!-- The authenticator app --%>
            <div class="p-4 space-y-3">
              <div class="flex flex-wrap items-center justify-between gap-3">
                <div class="flex items-center gap-3 min-w-0">
                  <.icon name="hero-device-phone-mobile" class="size-5 text-muted shrink-0" />
                  <div>
                    <p class="font-medium">{gettext("Authenticator app")}</p>
                    <p class="text-sm text-muted">
                      {if @totp_on,
                        do: gettext("A 6-digit code from your phone at every sign-in."),
                        else: gettext("Off: your password alone signs you in.")}
                    </p>
                  </div>
                </div>
                <div class="flex items-center gap-2" id="totp-status">
                  <.chip :if={@totp_on} tone={:ok}>{gettext("On")}</.chip>
                  <.chip :if={!@totp_on} tone={:warm}>{gettext("Off")}</.chip>
                  <.button :if={!@totp} phx-click="start_totp" id="start-totp" class="btn-sm">
                    {if @totp_on, do: gettext("Move to a new phone"), else: gettext("Turn on")}
                  </.button>
                </div>
              </div>

              <div :if={@totp} class="space-y-3 pt-1" id="totp-new">
                <p class="text-sm">
                  {gettext(
                    "Scan this code with the authenticator app on your phone, then enter the 6-digit code it shows."
                  )}
                </p>
                <div class="flex flex-wrap items-center gap-4">
                  <div class="bg-white p-2 rounded" aria-hidden="true">
                    {Phoenix.HTML.raw(qr(@totp, @current_account))}
                  </div>
                  <code class="font-mono text-sm" dir="ltr" id="totp-secret">
                    {Base.encode32(@totp, padding: false)}
                  </code>
                </div>
                <.form for={@check_form} id="totp-form" phx-submit="confirm_totp">
                  <div class="grid sm:grid-cols-2 gap-x-4">
                    <.input
                      field={@check_form[:current_password]}
                      type="password"
                      label={gettext("Current password")}
                      autocomplete="current-password"
                      value=""
                      required
                    />
                    <.input
                      field={@check_form[:code]}
                      label={gettext("Code from the app")}
                      inputmode="numeric"
                      autocomplete="one-time-code"
                      required
                    />
                  </div>
                  <div class="flex gap-2">
                    <.button variant="primary" class="btn-sm">{gettext("Confirm")}</.button>
                    <.button type="button" phx-click="cancel" class="btn-sm">
                      {gettext("Cancel")}
                    </.button>
                  </div>
                </.form>
              </div>
            </div>

            <%!-- Recovery codes --%>
            <div :if={@totp_on} class="p-4 space-y-3">
              <div class="flex flex-wrap items-center justify-between gap-3">
                <div class="flex items-center gap-3 min-w-0">
                  <.icon name="hero-key" class="size-5 text-muted shrink-0" />
                  <div>
                    <p class="font-medium">{gettext("Recovery codes")}</p>
                    <p :if={@left > 0} class="text-sm text-muted">
                      {ngettext(
                        "1 code left, each signs you in once without your phone.",
                        "%{count} codes left, each signs you in once without your phone.",
                        @left
                      )}
                    </p>
                    <p
                      :if={@left == 0}
                      class="text-sm text-warm-ink flex items-center gap-1"
                      id="no-codes"
                    >
                      <.icon name="hero-exclamation-triangle" class="size-4" />
                      {gettext("None left: without your phone you could not sign in.")}
                    </p>
                  </div>
                </div>
                <.button
                  :if={@confirm != "new_codes"}
                  phx-click="ask"
                  phx-value-for="new_codes"
                  id="new-codes-button"
                  class="btn-sm"
                >
                  {gettext("New recovery codes")}
                </.button>
              </div>

              <.form
                :if={@confirm == "new_codes"}
                for={@check_form}
                id="check-form"
                phx-submit="new_codes"
                class="flex flex-wrap items-end gap-2"
              >
                <div class="w-full sm:w-72">
                  <.input
                    field={@check_form[:current_password]}
                    type="password"
                    label={gettext("Current password")}
                    autocomplete="current-password"
                    value=""
                    required
                  />
                </div>
                <.button variant="primary" class="btn-sm mb-2">{gettext("Make new codes")}</.button>
                <.button type="button" phx-click="cancel" class="btn-sm mb-2">
                  {gettext("Cancel")}
                </.button>
              </.form>

              <div :if={@codes} class="space-y-2" id="new-codes">
                <p class="text-sm font-medium">
                  {gettext("Save these now: they are shown only once. The old codes no longer work.")}
                </p>
                <.recovery_codes codes={@codes} />
              </div>
            </div>

            <%!-- Off: tenant users only --%>
            <div :if={@totp_on and @optional} class="p-4 space-y-3">
              <div class="flex flex-wrap items-center justify-between gap-3">
                <div class="flex items-center gap-3 min-w-0">
                  <.icon name="hero-no-symbol" class="size-5 text-muted shrink-0" />
                  <div>
                    <p class="font-medium">{gettext("Turn off two-factor authentication")}</p>
                    <p class="text-sm text-muted">
                      {gettext("Your password alone will sign you in.")}
                    </p>
                  </div>
                </div>
                <.button
                  :if={@confirm != "disable"}
                  phx-click="ask"
                  phx-value-for="disable"
                  id="disable-totp-button"
                  class="btn-sm btn-ghost text-error"
                >
                  {gettext("Turn off")}
                </.button>
              </div>
              <.form
                :if={@confirm == "disable"}
                for={@check_form}
                id="disable-form"
                phx-submit="disable_totp"
                class="flex flex-wrap items-end gap-2"
              >
                <div class="w-full sm:w-72">
                  <.input
                    field={@check_form[:current_password]}
                    id="disable_current_password"
                    type="password"
                    label={gettext("Current password")}
                    autocomplete="current-password"
                    value=""
                    required
                  />
                </div>
                <.button id="disable-totp" class="btn-sm mb-2 btn-error">
                  {gettext("Turn off")}
                </.button>
                <.button type="button" phx-click="cancel" class="btn-sm mb-2">
                  {gettext("Cancel")}
                </.button>
              </.form>
            </div>
          </div>
        </.section>
      </section>

      <.header>
        {gettext("Your sessions")}
        <:subtitle>
          {gettext("Sessions end after %{minutes} minutes without activity and 12 hours after login.",
            minutes: div(@idle_timeout, 60)
          )}
        </:subtitle>
        <:actions>
          <.button phx-click="revoke_others" id="revoke-others">
            {gettext("Sign out everywhere else")}
          </.button>
        </:actions>
      </.header>
      <.live_component module={PagedTable} id="sessions" rows={@sessions}>
        <:col :let={s} label={gettext("Browser")}>
          <div class="flex items-center gap-3">
            <span class="size-8 shrink-0 rounded-[8px] grid place-items-center bg-accent-pale text-secondary">
              <.icon name="hero-computer-desktop" class="size-4" />
            </span>
            <div class="min-w-0">
              <span dir="ltr" class="block text-xs truncate max-w-md">{s.user_agent}</span>
              <span class="text-xs text-muted" dir="ltr">{s.ip}</span>
            </div>
          </div>
        </:col>
        <:col :let={s} label={gettext("Signed in")}>
          <span class="text-sm">{s.inserted_at}</span>
        </:col>
        <:col :let={s} label={gettext("Last active")}>
          <span class="text-sm">{s.last_seen_at}</span>
        </:col>
        <:action :let={s}>
          <.chip :if={s.id == @current_session.id} tone={:ok}>{gettext("This browser")}</.chip>
          <.link
            :if={s.id != @current_session.id}
            phx-click="revoke"
            phx-value-id={s.id}
            id={"revoke-#{s.id}"}
            class="btn btn-ghost btn-xs text-error"
          >
            <.icon name="hero-arrow-right-start-on-rectangle" class="size-4 rtl:rotate-180" />
            {gettext("Sign out")}
          </.link>
        </:action>
      </.live_component>
    </Layouts.app>
    """
  end
end
