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
     |> assign(page_title: gettext("My account"), totp: nil, codes: nil)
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
         check_form: to_form(%{}, as: :check)
       )}

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, totp: nil, check_form: to_form(%{}, as: :check))}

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
         |> assign(current_account: a, totp: nil, codes: codes)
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
         |> assign(current_account: a, codes: nil)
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
         |> assign(current_account: a, codes: codes)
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
          <div class="flex flex-wrap items-center gap-2" id="totp-status">
            <.chip :if={@totp_on} tone={:ok}>{gettext("On")}</.chip>
            <.chip :if={!@totp_on} tone={:warm}>{gettext("Off")}</.chip>
            <span :if={@totp_on and @left > 0} class="text-sm text-muted">
              {ngettext("1 recovery code left", "%{count} recovery codes left", @left)}
            </span>
          </div>
          <p
            :if={@totp_on and @left == 0 and !@codes}
            class="alert alert-warning text-sm"
            id="no-codes"
          >
            {gettext(
              "You have no recovery codes: without your phone you could not sign in. Make new ones below and keep them somewhere safe."
            )}
          </p>

          <div :if={@codes} class="space-y-2" id="new-codes">
            <p class="font-semibold">
              {gettext("Your recovery codes: save them now, they are shown only once.")}
            </p>
            <.recovery_codes codes={@codes} />
          </div>

          <div :if={@totp} class="space-y-3" id="totp-new">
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
                <.button variant="primary">{gettext("Confirm")}</.button>
                <.button type="button" phx-click="cancel">{gettext("Cancel")}</.button>
              </div>
            </.form>
          </div>

          <div :if={!@totp} class="space-y-4 pt-2">
            <.button phx-click="start_totp" id="start-totp">
              {if @totp_on, do: gettext("Move to a new phone"), else: gettext("Turn on")}
            </.button>
            <.form
              :if={@totp_on}
              for={@check_form}
              id="check-form"
              phx-submit="new_codes"
              class="space-y-2"
            >
              <div class="max-w-sm">
                <.input
                  field={@check_form[:current_password]}
                  type="password"
                  label={gettext("Current password, for new recovery codes")}
                  autocomplete="current-password"
                  value=""
                  required
                />
              </div>
              <.button id="new-codes-button">{gettext("New recovery codes")}</.button>
            </.form>
            <.form
              :if={@totp_on and @optional}
              for={@check_form}
              id="disable-form"
              phx-submit="disable_totp"
              class="space-y-2"
            >
              <div class="max-w-sm">
                <.input
                  field={@check_form[:current_password]}
                  id="disable_current_password"
                  type="password"
                  label={gettext("Current password, to turn 2FA off")}
                  autocomplete="current-password"
                  value=""
                  required
                />
              </div>
              <.button id="disable-totp" data-confirm={gettext("Turn off two-factor authentication?")}>
                {gettext("Turn off")}
              </.button>
            </.form>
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
