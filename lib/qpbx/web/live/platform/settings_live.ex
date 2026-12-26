defmodule QPBX.Web.Platform.SettingsLive do
  @moduledoc """
  Platform admin: the server's settings that used to need Ansible. Outgoing email (SMTP server,
  login, sender) with a test email, the human check on the sign-in pages, automatic updates
  (`qpbx upgrade`'s timer reads them), whether emergency calls are recorded, mobile push, and call and fax records to a syslog server
  (with a test line). An empty field
  uses the installation's value (shown as its hint); passwords and secrets are never shown,
  and an empty one keeps what is saved. Changes apply at once.
  """
  use QPBX.Web, :live_view
  import QPBX.Web.Platform.SettingsParts
  import QPBX.Web.Platform.EmailSettingsParts
  alias QPBX.Web.Platform.SettingsForms

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, socket |> assign(page_title: gettext("Settings")) |> SettingsForms.mount()}

  @impl true
  def handle_event(event, params, socket), do: SettingsForms.handle_event(event, params, socket)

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

      <.email_form
        email_form={@email_form}
        settings={@settings}
        installation={@installation}
        test_to={@test_to}
        test_result={@test_result}
      />

      <.captcha_form
        captcha_form={@captcha_form}
        captcha_default={@captcha_default}
        settings={@settings}
      />

      <.update_form update_form={@update_form} release={@release} />

      <.recording_form recording_form={@recording_form} />

      <.syslog_form
        syslog_form={@syslog_form}
        syslog_result={@syslog_result}
        log_export={@log_export}
      />

      <.directory_note refusal={@directory_refusal} />
      <.defaults_form defaults_form={@defaults_form} managed_by={@managed_by} />
      <.push_form push_form={@push_form} />
    </Layouts.app>
    """
  end
end
