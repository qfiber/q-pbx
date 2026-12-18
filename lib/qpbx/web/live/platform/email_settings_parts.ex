defmodule QPBX.Web.Platform.EmailSettingsParts do
  @moduledoc "The platform's outgoing email form and its test email (events: `QPBX.Web.Platform.SettingsForms`)."
  use QPBX.Web, :html

  attr :email_form, Phoenix.HTML.Form, required: true
  attr :settings, :any, required: true
  attr :installation, :map, required: true
  attr :test_to, :string, required: true
  attr :test_result, :any, required: true

  def email_form(assigns) do
    ~H"""
    <div>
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
    </div>
    """
  end
end
