defmodule QPBX.Web.Tenant.CallSettingsLive do
  @moduledoc """
  Tenant admin: how the company's calls behave (`/app/call-settings`, #71): the times and tries
  of `QPBX.Core.CallSettings`, the queue agents' pause reasons, the outside-line prefix (#87) and the limits on faxes by email. Until saved, its defaults.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.CallSettings
  alias QPBX.Web.Tenant.AgentStatus

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: gettext("Call settings"))
     |> load(Core.call_settings(socket.assigns.current_scope))}
  end

  defp load(socket, settings),
    do: assign(socket, settings: settings, form: to_form(Core.change_call_settings(settings)))

  defp invalid(socket, cs),
    do: {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate)))}

  @impl true
  def handle_event("validate", %{"call_settings" => attrs}, socket),
    do: invalid(socket, Core.change_call_settings(socket.assigns.settings, reasons(attrs)))

  def handle_event("save", %{"call_settings" => attrs}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Core.save_call_settings(scope, reasons(attrs), actor) do
      {:ok, settings} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Saved. The next call follows it."))
         |> load(settings)}

      {:error, cs} ->
        invalid(socket, cs)
    end
  end

  # One per line; the reasons shown translated are saved as their keys.
  defp reasons(attrs) do
    keys = Map.new(%CallSettings{}.pause_reasons, &{AgentStatus.reason_name(&1), &1})

    Map.replace_lazy(attrs, "pause_reasons", fn text ->
      for line <- String.split(text, "\n"),
          line = String.trim(line),
          do: Map.get(keys, line, line)
    end)
  end

  # The sections of the page: title, icon, hint and their fields, in order.
  defp sections do
    [
      {gettext("Voicemail"), "hero-microphone", nil,
       voicemail_max_seconds: gettext("Longest message (seconds)"),
       voicemail_silence_seconds: gettext("Silence that ends a message (seconds)"),
       voicemail_pin_tries: gettext("Wrong PINs before the call ends")},
      {gettext("Wake-up calls"), "hero-bell-alert", nil,
       wakeup_tries: gettext("Tries in all"),
       wakeup_retry_minutes: gettext("Minutes between tries"),
       wakeup_ring_seconds: gettext("The phone rings for (seconds)"),
       wakeup_snooze_minutes: gettext("Called again after 5 is pressed (minutes)")},
      {gettext("Outside calls"), "hero-phone-arrow-up-right", nil,
       outside_ring_seconds: gettext("An outside number rings for (seconds)")},
      {gettext("Calls started from the portal"), "hero-cursor-arrow-rays", nil,
       click_ring_seconds: gettext("Your own phone rings for (seconds)")},
      {gettext("Paging and intercom"), "hero-megaphone",
       gettext("For phones that do not answer by themselves."),
       paging_ring_seconds: gettext("A page rings for (seconds)"),
       intercom_ring_seconds: gettext("An intercom call rings for (seconds)")},
      {gettext("Menus, conference rooms and recordings"), "hero-squares-2x2", nil,
       ivr_digit_seconds: gettext("Wait for another digit in a menu (seconds)"),
       conference_pin_tries: gettext("Wrong conference PINs before the call ends"),
       announce_max_seconds: gettext("Most of the recording a called party hears first (seconds)")},
      {gettext("Queues"), "hero-queue-list", nil,
       queue_retry_seconds: gettext("Before the next agent is tried (seconds)"),
       queue_away_seconds: gettext("Before an agent whose phone was offline is tried (seconds)")},
      {gettext("After an emergency call"), "hero-shield-exclamation",
       gettext("Calls back to the number shown ring the phone that called for help first."),
       emergency_callback_minutes: gettext("For (minutes)")},
      {gettext("Faxes by email"), "hero-envelope",
       gettext("Past a limit, the sender's mail server is asked to try again later."),
       fax_mail_sender_per_hour: gettext("Most in an hour from one sender"),
       fax_mail_box_per_hour: gettext("Most in an hour from one fax box")}
    ]
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, sections: sections())

    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Call settings")}
        <:subtitle>{gettext("Times and tries, for every call of your organization.")}</:subtitle>
      </.header>

      <.form for={@form} id="call-settings-form" phx-change="validate" phx-submit="save">
        <.range_sections form={@form} sections={@sections} range={&CallSettings.range/1}>
          <.section
            title={gettext("Pause reasons")}
            icon="hero-pause-circle"
            hint={
              gettext(
                "What queue agents can pause for, one per line, 9 at most. On a phone, the digit after the pause code picks one: 1 is the first."
              )
            }
          >
            <.input
              type="textarea"
              name="call_settings[pause_reasons]"
              id="call_settings_pause_reasons"
              value={
                Enum.map_join(@form[:pause_reasons].value || [], "\n", &AgentStatus.reason_name/1)
              }
              rows="6"
              dir="auto"
              label={gettext("Reasons")}
              errors={Enum.map(@form[:pause_reasons].errors, &translate_error/1)}
            />
          </.section>
          <.section
            title={gettext("Outside line")}
            icon="hero-arrow-up-right"
            hint={
              gettext(
                "Digits phones may dial before an outside number, such as 9: they are taken off before the number is dialled. Emergency numbers work with and without them. No number of your organization may start with them."
              )
            }
          >
            <.input
              field={@form[:outside_prefix]}
              inputmode="numeric"
              label={gettext("Outside-line prefix (none: leave empty)")}
            />
            <.input
              type="checkbox"
              field={@form[:outside_prefix_only]}
              label={gettext("Outside numbers need the prefix")}
            />
          </.section>
        </.range_sections>
        <.form_actions>
          <.button variant="primary">{gettext("Save")}</.button>
        </.form_actions>
      </.form>
    </Layouts.app>
    """
  end
end
