defmodule QPBX.Web.Platform.SettingsForms do
  @moduledoc """
  The platform settings' forms, shared by the settings page and the welcome page: their
  assigns (`mount/1`) and events (`handle_event/3`). An empty field uses the installation's
  value; passwords and secrets are never shown, and an empty one keeps what is saved.
  """
  use Gettext, backend: QPBX.Web.Gettext
  import Phoenix.Component, only: [assign: 2, to_form: 2]
  import Phoenix.LiveView, only: [put_flash: 3]
  alias QPBX.Core
  alias QPBX.Web.LiveHelpers

  @fields %{
    email: ~w(smtp_host smtp_port smtp_username smtp_password mail_from),
    captcha: ~w(captcha_provider captcha_site_key captcha_secret pow_max_number pow_with_captcha),
    push: ~w(push_provider push_url push_notifications),
    defaults: ~w(default_timezone default_locale date_format clock),
    update: ~w(auto_update auto_update_hour os_update_checks os_update_alerts),
    recording: ~w(record_emergency_calls),
    syslog:
      ~w(syslog_enabled syslog_audit syslog_server_logs syslog_host syslog_port syslog_transport
         syslog_ca_pem)
  }

  @areas Map.new(@fields, fn {as, _} -> {Atom.to_string(as), as} end)
  @form_keys %{
    email: :email_form,
    captcha: :captcha_form,
    push: :push_form,
    defaults: :defaults_form,
    update: :update_form,
    recording: :recording_form,
    syslog: :syslog_form
  }

  @doc "The forms' assigns."
  def mount(socket) do
    socket
    |> LiveHelpers.managed([])
    |> assign(
      installation: QPBX.Notify.installation_email(),
      captcha_default: Application.get_env(:qpbx, QPBX.Web.Captcha, [])[:provider] || :pow,
      test_to: socket.assigns.current_account.email,
      test_result: nil,
      syslog_result: nil,
      release: QPBX.Web.ServerInfo.release()
    )
    |> load()
  end

  defp load(socket) do
    s = Core.platform_settings()

    forms =
      for as <- Map.keys(@fields),
          do: {@form_keys[as], to_form(Core.change_platform_settings(s), as: as)}

    assign(socket, [{:settings, s}, {:log_export, Core.log_export_state()} | forms])
  end

  @doc "Handles a settings form's event."
  def handle_event("validate_" <> area, params, socket) when is_map_key(@areas, area) do
    as = @areas[area]
    p = Map.take(params[area] || %{}, @fields[as])

    form =
      socket.assigns.settings
      |> Core.change_platform_settings(p)
      |> Map.put(:action, :validate)
      |> to_form(as: as)

    {:noreply, assign(socket, [{@form_keys[as], form}])}
  end

  def handle_event("save_email", %{"email" => p}, socket), do: save(socket, p, :email)
  def handle_event("save_captcha", %{"captcha" => p}, socket), do: save(socket, p, :captcha)
  def handle_event("save_push", %{"push" => p}, socket), do: save(socket, p, :push)
  def handle_event("save_defaults", %{"defaults" => p}, socket), do: save(socket, p, :defaults)
  def handle_event("save_update", %{"update" => p}, socket), do: save(socket, p, :update)
  def handle_event("save_recording", %{"recording" => p}, socket), do: save(socket, p, :recording)
  def handle_event("save_syslog", %{"syslog" => p}, socket), do: save(socket, p, :syslog)

  def handle_event("reset_email", _, socket),
    do: save(socket, Map.new(@fields.email, &{&1, nil}), :email)

  def handle_event("reset_captcha", _, socket),
    do:
      save(
        socket,
        Map.new(@fields.captcha, &{&1, nil}) |> Map.put("pow_with_captcha", false),
        :captcha
      )

  def handle_event("test_email", %{"test" => %{"to" => to}}, socket) do
    result = QPBX.Notify.send_test_email(String.trim(to), socket.assigns.locale)
    {:noreply, assign(socket, test_to: to, test_result: result)}
  end

  def handle_event("test_syslog", _, socket),
    do:
      {:noreply,
       assign(socket, syslog_result: QPBX.Integrations.syslog_test(Core.platform_settings()))}

  defp save(socket, params, as) do
    case Core.update_platform_settings(
           Map.take(params, @fields[as]),
           socket.assigns.current_account
         ) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, gettext("Saved. It applies at once.")) |> load()}

      # Its dates and clock changed on a page opened before the cell joined.
      {:error, :directory} ->
        {:noreply, socket |> LiveHelpers.set_by_directory() |> load()}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply,
         assign(socket, [{@form_keys[as], to_form(Map.put(cs, :action, :update), as: as)}])}
    end
  end
end
