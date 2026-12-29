defmodule QPBX.Web.Account.AccountLive do
  @moduledoc """
  My account (`/app/account`, `/platform/account`), for everyone signed in: name and language,
  password, two-factor authentication (a new phone, off while a passkey remains), passkeys and
  security keys, recovery codes, and the sessions. Credential changes ask for the current password
  (changes of a second factor its current code too, counted as sign-in attempts) and sign out the
  other sessions. A forgotten password is not reset here: an admin sends a setup link.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.Account.AccountParts
  alias QPBX.Web.Locale

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: gettext("My account"), totp: nil, codes: nil, confirm: nil)
     # A browser makes no passkey of the base domain on a domain of a company's own.
     |> assign(passkeys_here: not Core.custom_domain?(socket.host_uri.host))
     |> assign(directory: directory(socket.assigns.current_account))
     |> assign_sign_in_ip()
     |> forms()
     |> load()}
  end

  # The address where this account is managed, or nil: here.
  defp directory(%{from_directory: true}),
    do: with(%{address: address} <- QPBX.Directory.membership(), do: address)

  defp directory(_account), do: nil

  defp load(socket) do
    assign(socket,
      sessions: Core.list_my_sessions(socket.assigns.current_scope),
      passkeys: Core.list_passkeys(socket.assigns.current_account),
      passkey: nil
    )
  end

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

  # Core refuses these changes as well.
  @impl true
  def handle_event(event, _params, %{assigns: %{directory: address}} = socket)
      when address != nil and event not in ["revoke", "revoke_others"],
      do: {:noreply, socket}

  ## Profile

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
  def handle_event("ask", %{"for" => "add_passkey"}, socket) do
    socket = assign(socket, passkey: Core.passkey_registration(socket.assigns.current_account))

    {:noreply,
     assign(socket, confirm: "add_passkey", totp: nil, check_form: to_form(%{}, as: :check))}
  end

  def handle_event("ask", %{"for" => what}, socket)
      when what in ["new_codes", "disable"] or
             (byte_size(what) > 15 and binary_part(what, 0, 15) == "remove_passkey:"),
      do:
        {:noreply, assign(socket, confirm: what, totp: nil, check_form: to_form(%{}, as: :check))}

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, totp: nil, confirm: nil, check_form: to_form(%{}, as: :check))}

  def handle_event("confirm_totp", %{"check" => c}, socket) do
    a = socket.assigns.current_account

    case Core.set_my_totp(
           a,
           proof(socket, c),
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

    case Core.disable_my_totp(a, proof(socket, c), keep(socket)) do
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
    case Core.new_recovery_codes(socket.assigns.current_account, proof(socket, c)) do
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

  ## Passkeys

  def handle_event("add_passkey", %{"check" => c}, socket) do
    a = socket.assigns.current_account
    {challenge, _} = socket.assigns.passkey || {nil, nil}
    params = Map.take(c, ["attestation", "client_data", "name"])

    case challenge &&
           Core.add_passkey(a, proof(socket, c), challenge, params, keep(socket)) do
      {:ok, a, codes} ->
        {:noreply,
         socket
         |> assign(current_account: a, codes: codes, confirm: nil)
         |> put_flash(:info, gettext("Passkey added. Your other sessions were signed out."))
         |> load()}

      # A new challenge each try: the browser's answer is good for one only.
      error ->
        why = with({:error, why} <- error, do: why)

        {:noreply,
         socket
         |> assign(passkey: Core.passkey_registration(a), check_form: failed(c, why))}
    end
  end

  def handle_event("remove_passkey", %{"check" => c}, socket) do
    a = socket.assigns.current_account

    case Core.remove_passkey(a, c["id"] || "", proof(socket, c), keep(socket)) do
      {:ok, a} ->
        {:noreply,
         socket
         |> assign(current_account: a, codes: nil, confirm: nil)
         |> put_flash(:info, gettext("Passkey removed."))
         |> load()}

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
        :code -> [code: {gettext("is not valid; try the next one"), []}]
        w when w in [:password, :current_code, :blocked] -> [check_error(w)]
        :required -> [current_password: {gettext("every account keeps a second factor"), []}]
        :invalid -> [name: {gettext("the passkey was not accepted; try again"), []}]
        _ -> [current_password: {gettext("could not be changed"), []}]
      end

    to_form(
      %{"code" => c["code"], "name" => c["name"], "current_password" => "", "current_code" => ""},
      as: :check,
      errors: errors,
      action: :validate
    )
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        totp_on: Core.totp_enabled?(assigns.current_account),
        left: Core.recovery_codes_left(assigns.current_account)
      )

    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("My account")}
        <:subtitle>
          <span dir="ltr">{@current_account.email}</span>
          <span :if={!@directory}>
            · {gettext("Forgot your password? An administrator sends you a new setup link.")}
          </span>
        </:subtitle>
      </.header>

      <p :if={@directory} id="on-directory" class="alert alert-info text-sm">
        <span>
          {gettext("This account is managed on the directory: name, password and second factor.")}
          <a href={@directory} class="link" dir="ltr">{@directory}</a>
        </span>
      </p>

      <section
        :if={!@directory}
        class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 sm:p-6 divide-y divide-base-300"
      >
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
          :if={!@current_account.hashed_password}
          title={gettext("Sign-in")}
          icon="hero-finger-print"
        >
          <p class="text-sm">
            {gettext("You sign in with your organization's account; its password is changed there.")}
          </p>
        </.section>

        <.section
          :if={@current_account.hashed_password}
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

        <AccountParts.two_factor
          :if={@current_account.hashed_password}
          totp={@totp}
          totp_on={@totp_on}
          left={@left}
          confirm={@confirm}
          codes={@codes}
          check_form={@check_form}
          current_account={@current_account}
          passkeys={@passkeys}
          passkeys_here={@passkeys_here}
          passkey_options={@passkey && elem(@passkey, 1)}
        />
      </section>

      <.header>
        {gettext("Your sessions")}
        <:subtitle>
          {gettext(
            "Sessions end after %{minutes} minutes without activity and %{hours} hours after login.",
            minutes: div(@idle_timeout, 60),
            hours: Core.platform_limits().session_hours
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
          <span class="text-sm">{local_time(s.inserted_at, nil)}</span>
        </:col>
        <:col :let={s} label={gettext("Last active")}>
          <span class="text-sm">{local_time(s.last_seen_at, nil)}</span>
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
