defmodule QPBX.Web.Platform.SettingsLive do
  @moduledoc """
  Platform admin: the server's settings that used to need Ansible. Outgoing email (SMTP server,
  login, sender) with a test email, the human check on the sign-in pages, automatic updates
  (`qpbx upgrade`'s timer reads them), mobile push, and call and fax records to a syslog server
  (with a test line). An empty field
  uses the installation's value (shown as its hint); passwords and secrets are never shown,
  and an empty one keeps what is saved. Changes apply at once.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.PlatformSettings

  @email_fields ~w(smtp_host smtp_port smtp_username smtp_password mail_from)
  @captcha_fields ~w(captcha_provider captcha_site_key captcha_secret pow_max_number)
  @push_fields ~w(push_provider push_url push_notifications)
  @update_fields ~w(auto_update auto_update_hour)
  @syslog_fields ~w(syslog_enabled syslog_host syslog_port syslog_transport)

  # Strength presets: numbers a browser searches, and the average time on a computer measured
  # at about 125,000 tries a second (quoted conservatively; phones are slower).
  @strengths [
    {30_000, :light},
    {60_000, :normal},
    {200_000, :strong},
    {600_000, :very_strong},
    {1_500_000, :maximum}
  ]

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: gettext("Settings"),
       installation: QPBX.Notify.installation_email(),
       captcha_default: Application.get_env(:qpbx, QPBX.Web.Captcha, [])[:provider] || :pow,
       test_to: socket.assigns.current_account.email,
       test_result: nil,
       syslog_result: nil
     )
     |> load()}
  end

  defp load(socket) do
    s = Core.platform_settings()

    assign(socket,
      settings: s,
      email_form: to_form(Core.change_platform_settings(s), as: :email),
      captcha_form: to_form(Core.change_platform_settings(s), as: :captcha),
      push_form: to_form(Core.change_platform_settings(s), as: :push),
      update_form: to_form(Core.change_platform_settings(s), as: :update),
      syslog_form: to_form(Core.change_platform_settings(s), as: :syslog)
    )
  end

  @impl true
  def handle_event("validate_email", %{"email" => p}, socket),
    do: {:noreply, assign(socket, email_form: form(socket, p, @email_fields, :email))}

  def handle_event("validate_captcha", %{"captcha" => p}, socket),
    do: {:noreply, assign(socket, captcha_form: form(socket, p, @captcha_fields, :captcha))}

  def handle_event("validate_push", %{"push" => p}, socket),
    do: {:noreply, assign(socket, push_form: form(socket, p, @push_fields, :push))}

  def handle_event("validate_update", %{"update" => p}, socket),
    do: {:noreply, assign(socket, update_form: form(socket, p, @update_fields, :update))}

  def handle_event("validate_syslog", %{"syslog" => p}, socket),
    do: {:noreply, assign(socket, syslog_form: form(socket, p, @syslog_fields, :syslog))}

  def handle_event("save_syslog", %{"syslog" => p}, socket),
    do: save(socket, Map.take(p, @syslog_fields), :syslog_form, :syslog)

  # A test line to the server as saved.
  def handle_event("test_syslog", _, socket) do
    result = QPBX.Integrations.syslog_test(Core.platform_settings())
    {:noreply, assign(socket, syslog_result: result)}
  end

  def handle_event("save_update", %{"update" => p}, socket),
    do: save(socket, Map.take(p, @update_fields), :update_form, :update)

  def handle_event("save_push", %{"push" => p}, socket),
    do: save(socket, Map.take(p, @push_fields), :push_form, :push)

  def handle_event("save_email", %{"email" => p}, socket),
    do: save(socket, Map.take(p, @email_fields), :email_form, :email)

  def handle_event("save_captcha", %{"captcha" => p}, socket),
    do: save(socket, Map.take(p, @captcha_fields), :captcha_form, :captcha)

  def handle_event("reset_email", _, socket),
    do: save(socket, Map.new(@email_fields, &{&1, nil}), :email_form, :email)

  def handle_event("reset_captcha", _, socket),
    do: save(socket, Map.new(@captcha_fields, &{&1, nil}), :captcha_form, :captcha)

  def handle_event("test_email", %{"test" => %{"to" => to}}, socket) do
    result = QPBX.Notify.send_test_email(String.trim(to), socket.assigns.locale)
    {:noreply, assign(socket, test_to: to, test_result: result)}
  end

  defp form(socket, params, fields, as) do
    socket.assigns.settings
    |> Core.change_platform_settings(Map.take(params, fields))
    |> Map.put(:action, :validate)
    |> to_form(as: as)
  end

  defp save(socket, attrs, form_key, as) do
    case Core.update_platform_settings(attrs, socket.assigns.current_account) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, gettext("Saved. It applies at once.")) |> load()}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, [{form_key, to_form(Map.put(cs, :action, :update), as: as)}])}
    end
  end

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
        {gettext("Settings")}
        <:subtitle>
          {gettext(
            "Server-wide settings. An empty field uses the installation's value, shown as its hint. Changes apply at once."
          )}
        </:subtitle>
      </.header>

      <.form for={@email_form} id="email-form" phx-change="validate_email" phx-submit="save_email">
        <.section
          title={gettext("Outgoing email")}
          icon="hero-envelope"
          hint={
            gettext(
              "The mail server every email goes through: alerts, voicemail, setup links. With a login, the connection must be encrypted (TLS)."
            )
          }
        >
          <div class="grid sm:grid-cols-[2fr_1fr] gap-x-4">
            <.input
              field={@email_form[:smtp_host]}
              label={gettext("Mail server")}
              placeholder={@installation.host}
              dir="ltr"
            />
            <.input
              field={@email_form[:smtp_port]}
              type="number"
              label={gettext("Port")}
              placeholder={@installation.port && to_string(@installation.port)}
            />
            <.input
              field={@email_form[:smtp_username]}
              label={gettext("Login (empty: none)")}
              placeholder={@installation.username}
              autocomplete="off"
              dir="ltr"
            />
            <.input
              field={@email_form[:smtp_password]}
              type="password"
              value=""
              label={
                if @settings.smtp_password,
                  do: gettext("Password (saved; empty keeps it)"),
                  else: gettext("Password")
              }
              autocomplete="new-password"
              dir="ltr"
            />
          </div>
          <div class="max-w-md">
            <.input
              field={@email_form[:mail_from]}
              type="email"
              label={gettext("Sender address")}
              placeholder={@installation.from}
              dir="ltr"
            />
          </div>
        </.section>
        <.form_actions>
          <.button variant="primary" id="save-email">{gettext("Save")}</.button>
          <.button
            type="button"
            phx-click="reset_email"
            id="reset-email"
            class="btn btn-ghost"
            data-confirm={gettext("Go back to the installation's email settings?")}
          >
            {gettext("Use the installation's settings")}
          </.button>
        </.form_actions>
      </.form>

      <form id="test-email-form" phx-submit="test_email" class="flex flex-wrap items-end gap-3">
        <label class="block grow min-w-60">
          <span class="text-sm">{gettext("Send a test email to")}</span>
          <input
            type="email"
            name="test[to]"
            value={@test_to}
            class="input w-full"
            dir="ltr"
            required
          />
        </label>
        <.button id="send-test-email" phx-disable-with={gettext("Sending...")}>
          <.icon name="hero-paper-airplane" class="size-4" /> {gettext("Send test email")}
        </.button>
        <p :if={@test_result == :ok} id="test-email-ok" class="w-full text-sm text-success">
          <.icon name="hero-check-circle" class="size-4" />
          {gettext("Sent. Check the inbox of %{to}.", to: @test_to)}
        </p>
        <p
          :if={match?({:error, _}, @test_result)}
          id="test-email-error"
          class="w-full text-sm text-error"
        >
          <.icon name="hero-exclamation-triangle" class="size-4" />
          {gettext("Not sent: %{reason}", reason: elem(@test_result, 1))}
        </p>
      </form>

      <.form
        for={@captcha_form}
        id="captcha-form"
        phx-change="validate_captcha"
        phx-submit="save_captcha"
      >
        <.section
          title={gettext("Sign-in protection")}
          icon="hero-shield-check"
          hint={
            gettext(
              "The human check on the login and account setup pages. Proof of work runs in the browser with no outside service."
            )
          }
        >
          <div class="max-w-md">
            <.input
              field={@captcha_form[:captcha_provider]}
              type="select"
              label={gettext("Check")}
              prompt={gettext("The installation's (%{name})", name: provider_label(@captcha_default))}
              options={Enum.map(PlatformSettings.captcha_providers(), &{provider_label(&1), &1})}
            />
          </div>
          <div :if={pow?(@captcha_form, @captcha_default)} class="max-w-md" id="pow-strength">
            <.input
              field={@captcha_form[:pow_max_number]}
              type="select"
              label={gettext("Proof-of-work strength")}
              prompt={gettext("Normal (the default)")}
              options={for {n, level} <- strengths(), do: {strength_label(level), n}}
            />
            <p class="text-xs text-muted -mt-1 mb-2">
              {gettext(
                "Stronger costs bots more on every attempt, and makes people wait longer on the sign-in pages. Times are for a computer; phones take longer."
              )}
            </p>
          </div>
          <div class="grid sm:grid-cols-2 gap-x-4">
            <.input
              field={@captcha_form[:captcha_site_key]}
              label={gettext("Site key (outside services)")}
              dir="ltr"
            />
            <.input
              field={@captcha_form[:captcha_secret]}
              type="password"
              value=""
              label={
                if @settings.captcha_secret,
                  do: gettext("Secret (saved; empty keeps it)"),
                  else: gettext("Secret (outside services)")
              }
              autocomplete="new-password"
              dir="ltr"
            />
          </div>
        </.section>
        <.form_actions>
          <.button variant="primary" id="save-captcha">{gettext("Save")}</.button>
          <.button
            type="button"
            phx-click="reset_captcha"
            id="reset-captcha"
            class="btn btn-ghost"
            data-confirm={gettext("Go back to the installation's sign-in check?")}
          >
            {gettext("Use the installation's settings")}
          </.button>
        </.form_actions>
      </.form>

      <.form for={@update_form} id="update-form" phx-change="validate_update" phx-submit="save_update">
        <.section
          title={gettext("Updates")}
          icon="hero-arrow-path"
          hint={
            gettext(
              "New releases are installed by qpbx upgrade on the server: it checks the server and the release first, waits for calls to end, and puts the previous version back (and the database, if it changed) when anything fails after it, with an alert. Automatic updates run it at the chosen hour."
            )
          }
        >
          <div class="grid gap-4 sm:grid-cols-2 max-w-xl">
            <.input
              field={@update_form[:auto_update]}
              type="select"
              label={gettext("Automatic updates")}
              options={[
                {gettext("Off"), "off"},
                {gettext("Only tell me (an alert)"), "notify"},
                {gettext("Security releases only"), "security"},
                {gettext("Every release"), "all"}
              ]}
            />
            <.input
              field={@update_form[:auto_update_hour]}
              type="select"
              label={gettext("At (server time)")}
              options={for h <- 0..23, do: {String.pad_leading("#{h}", 2, "0") <> ":00", h}}
            />
          </div>
        </.section>
        <.form_actions>
          <.button variant="primary" id="save-update">{gettext("Save")}</.button>
        </.form_actions>
      </.form>

      <.form for={@syslog_form} id="syslog-form" phx-change="validate_syslog" phx-submit="save_syslog">
        <.section
          title={gettext("Call records to syslog")}
          icon="hero-document-text"
          hint={
            gettext(
              "Sends every finished call and every fax of every company, one line each (RFC 5424, the record as JSON), to your log server or SIEM. Lines wait here while the server cannot be reached."
            )
          }
        >
          <.input
            field={@syslog_form[:syslog_enabled]}
            type="checkbox"
            label={gettext("Send call and fax records")}
          />
          <div class="grid gap-4 sm:grid-cols-3 max-w-2xl">
            <.input field={@syslog_form[:syslog_host]} label={gettext("Server")} dir="ltr" />
            <.input
              field={@syslog_form[:syslog_transport]}
              type="select"
              label={gettext("Transport")}
              options={[{"UDP", "udp"}, {"TCP", "tcp"}, {gettext("TLS (encrypted)"), "tls"}]}
            />
            <.input
              field={@syslog_form[:syslog_port]}
              type="number"
              label={gettext("Port (empty: 514, or 6514 for TLS)")}
              dir="ltr"
            />
          </div>
        </.section>
        <.form_actions>
          <.button variant="primary" id="save-syslog">{gettext("Save")}</.button>
          <.button type="button" id="test-syslog" phx-click="test_syslog">
            {gettext("Send a test line")}
          </.button>
        </.form_actions>
        <p :if={@syslog_result == :ok} id="syslog-ok" class="mt-4 text-sm text-success">
          <.icon name="hero-check-circle" class="size-4" />
          {gettext("Sent. Look for a line with message id test from qpbx.")}
        </p>
        <p :if={match?({:error, _}, @syslog_result)} id="syslog-error" class="mt-4 text-sm text-error">
          <.icon name="hero-exclamation-triangle" class="size-4" />
          {gettext("Not sent: %{reason}", reason: elem(@syslog_result, 1))}
        </p>
      </.form>

      <.form for={@push_form} id="push-form" phx-change="validate_push" phx-submit="save_push">
        <.section
          title={gettext("Mobile push")}
          icon="hero-device-phone-mobile"
          hint={
            gettext(
              "Wakes a mobile app (Meow) for an incoming call, the way the FreePBX Meow Push module does, through a push gateway that holds the app's push keys (qFiber's by default)."
            )
          }
        >
          <div class="max-w-md">
            <.input
              field={@push_form[:push_provider]}
              type="select"
              label={gettext("Push")}
              options={[{gettext("Off"), "none"}, {gettext("Push gateway"), "gateway"}]}
            />
          </div>
          <div :if={to_string(@push_form[:push_provider].value) == "gateway"} id="push-gateway">
            <div class="max-w-xl">
              <.input
                field={@push_form[:push_url]}
                label={gettext("Gateway address (empty: qFiber's)")}
                placeholder={PlatformSettings.default_push_url()}
                dir="ltr"
              />
            </div>
            <p class="text-xs text-muted -mt-1 mb-2">
              {gettext(
                "Each company pastes its own token (made for its SIP domain) on its Mobile app page. A token is sent only to the gateway it was saved for: changing the address to another server makes every company paste theirs again."
              )}
            </p>
            <.input
              field={@push_form[:push_notifications]}
              type="checkbox"
              label={gettext("Also push notifications (missed calls, voicemail, warnings)")}
            />
            <p class="text-xs text-muted -mt-1 mb-2">
              {gettext("Switch this on only when the gateway delivers notification pushes.")}
            </p>
          </div>
        </.section>
        <.form_actions>
          <.button variant="primary" id="save-push">{gettext("Save")}</.button>
        </.form_actions>
      </.form>
    </Layouts.app>
    """
  end

  defp strengths, do: @strengths

  # Proof of work is in use when chosen here, or when nothing is chosen and the installation's is.
  defp pow?(form, default) do
    case Phoenix.HTML.Form.input_value(form, :captcha_provider) do
      v when v in [nil, ""] -> default == :pow
      v -> to_string(v) == "pow"
    end
  end

  defp strength_label(:light), do: gettext("Light (about 0.2 s)")
  defp strength_label(:normal), do: gettext("Normal (about 0.3 s)")
  defp strength_label(:strong), do: gettext("Strong (about 1 s)")
  defp strength_label(:very_strong), do: gettext("Very strong (about 3 s)")
  defp strength_label(:maximum), do: gettext("Maximum (about 8 s)")

  defp provider_label(p) when is_atom(p), do: provider_label(Atom.to_string(p))
  defp provider_label("pow"), do: gettext("Proof of work (built in)")
  defp provider_label("turnstile"), do: "Cloudflare Turnstile"
  defp provider_label("friendly_captcha"), do: "Friendly Captcha"
  defp provider_label("captcha_eu"), do: "Captcha.eu"
  defp provider_label("none"), do: gettext("None")
  defp provider_label(other), do: other
end
