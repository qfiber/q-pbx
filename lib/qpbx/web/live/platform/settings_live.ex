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
  import QPBX.Web.Platform.SettingsParts
  alias QPBX.Core

  @email_fields ~w(smtp_host smtp_port smtp_username smtp_password mail_from)
  @captcha_fields ~w(captcha_provider captcha_site_key captcha_secret pow_max_number
                     pow_with_captcha)
  @push_fields ~w(push_provider push_url push_notifications)
  @defaults_fields ~w(default_timezone default_locale date_format clock)
  @update_fields ~w(auto_update auto_update_hour os_update_checks os_update_alerts)
  @syslog_fields ~w(syslog_enabled syslog_host syslog_port syslog_transport)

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
       syslog_result: nil,
       release: QPBX.Web.ServerInfo.release()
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
      defaults_form: to_form(Core.change_platform_settings(s), as: :defaults),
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

  def handle_event("save_defaults", %{"defaults" => p}, socket),
    do: save(socket, Map.take(p, @defaults_fields), :defaults_form, :defaults)

  def handle_event("save_push", %{"push" => p}, socket),
    do: save(socket, Map.take(p, @push_fields), :push_form, :push)

  def handle_event("save_email", %{"email" => p}, socket),
    do: save(socket, Map.take(p, @email_fields), :email_form, :email)

  def handle_event("save_captcha", %{"captcha" => p}, socket),
    do: save(socket, Map.take(p, @captcha_fields), :captcha_form, :captcha)

  def handle_event("reset_email", _, socket),
    do: save(socket, Map.new(@email_fields, &{&1, nil}), :email_form, :email)

  def handle_event("reset_captcha", _, socket),
    do:
      save(
        socket,
        Map.new(@captcha_fields, &{&1, nil}) |> Map.put("pow_with_captcha", false),
        :captcha_form,
        :captcha
      )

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
    <Layouts.app flash={@flash} {@shell}>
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

      <.captcha_form
        captcha_form={@captcha_form}
        captcha_default={@captcha_default}
        settings={@settings}
      />

      <.update_form update_form={@update_form} release={@release} />

      <.syslog_form syslog_form={@syslog_form} syslog_result={@syslog_result} />

      <.defaults_form defaults_form={@defaults_form} />
      <.push_form push_form={@push_form} />
    </Layouts.app>
    """
  end
end
