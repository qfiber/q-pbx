defmodule QPBX.Web.Platform.LimitsLive do
  @moduledoc """
  Platform admin: the platform's limits (`/platform/limits`, `QPBX.Core.PlatformLimits`, #71):
  sign-in and sessions, when alerts are raised and told, the API and webhooks, upload sizes.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.PlatformLimits

  @impl true
  def mount(_params, _session, socket),
    do:
      {:ok,
       socket
       |> managed(["save"])
       |> assign(page_title: gettext("Limits"))
       |> load(Core.platform_limits())}

  defp load(socket, limits),
    do: assign(socket, limits: limits, form: to_form(Core.change_platform_limits(limits)))

  defp invalid(socket, cs),
    do: {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate)))}

  @impl true
  def handle_event("validate", %{"platform_limits" => attrs}, socket),
    do: invalid(socket, Core.change_platform_limits(socket.assigns.limits, attrs))

  def handle_event("save", %{"platform_limits" => attrs}, socket) do
    case Core.update_platform_limits(attrs, socket.assigns.current_account) do
      {:ok, limits} ->
        {:noreply, socket |> put_flash(:info, gettext("Saved.")) |> load(limits)}

      {:error, cs} ->
        invalid(socket, cs)
    end
  end

  # The sections of the page: title, icon, hint and their fields, in order.
  defp sections do
    [
      {gettext("Sign-in"), "hero-lock-closed",
       gettext("Failed sign-ins from one address block it, the second time for longer."),
       login_failures: gettext("Failed sign-ins before a block"),
       login_block_hours: gettext("First block (hours)"),
       login_next_block_hours: gettext("Next blocks (hours)")},
      {gettext("Sessions"), "hero-clock",
       gettext(
         "12 hours and 15 minutes are the most. A new length counts from the next sign-in."
       ),
       session_hours: gettext("Signed out after (hours)"),
       session_idle_minutes: gettext("Signed out without activity after (minutes)")},
      {gettext("When an alert is raised"), "hero-bell-alert", nil,
       [
         poor_calls: gettext("Calls with poor audio in one organization"),
         poor_calls_minutes: gettext("…within (minutes)"),
         phone_offline_minutes: gettext("A phone offline for (minutes)"),
         recording_storage_percent: gettext("An organization's recording storage used (%)"),
         crashes: gettext("Crashes of one part of the system"),
         crashes_minutes: gettext("…within (minutes)")
       ] ++ silent()},
      {gettext("How often alerts are told"), "hero-envelope",
       gettext(
         "What is held back by email is always in the portal. Critical alerts have a limit of their own: 60 an hour, or yours if it is higher. Each organization's emails count by themselves."
       ),
       alert_repeat_minutes: gettext("The same alert again after (minutes)"),
       alert_emails_per_hour: gettext("Emails to one address in an hour")},
      {gettext("API and webhooks"), "hero-code-bracket",
       gettext("An organization's keys follow its plan."),
       api_requests_per_minute: gettext("Requests a minute for a platform key"),
       webhook_retry_hours: gettext("A webhook is tried again for (hours)"),
       provisioning_requests_per_minute: gettext("Phone settings files a minute from one address")},
      {gettext("Uploads"), "hero-arrow-up-tray",
       gettext(
         "A backup is kept in the server's memory while it is read: it needs that much free."
       ),
       fax_upload_mb: gettext("Largest fax document (MB)"),
       audio_upload_mb: gettext("Largest recording or greeting (MB)"),
       backup_upload_mb: gettext("Largest FreePBX backup (MB)"),
       csv_upload_mb: gettext("Largest CSV file to import (MB)"),
       csv_rows: gettext("Most rows in a CSV file")}
    ] ++
      if(QPBX.Directory.enabled?(), do: [directory(), cell(), move()], else: []) ++
      if(QPBX.Directory.managed_by(), do: [cell(), move()], else: [])
  end

  defp silent do
    if QPBX.Directory.enabled?(),
      do: [directory_silent_minutes: gettext("A cell not heard of for (minutes)")],
      else: []
  end

  defp cell do
    {gettext("Names in the central directory"), "hero-identification",
     gettext(
       "An organization or reseller that tries many names already in use elsewhere can add none for an hour."
     ), directory_taken_per_organization: gettext("Names in use elsewhere, tried in an hour")}
  end

  defp move do
    {gettext("Moving an organization to another cell"), "hero-truck",
     gettext("Slower leaves more of the line to calls."),
     [move_mbit_per_second: gettext("How fast a cell sends it (Mbit a second)")] ++
       if(QPBX.Directory.enabled?(),
         do: [move_keep_days: gettext("The old cell keeps its copy, locked, for (days)")],
         else: []
       )}
  end

  defp directory do
    {gettext("Directory"), "hero-server-stack",
     gettext(
       "For each cell. One that asks for many names of other cells is refused for an hour."
     ),
     directory_names_per_cell: gettext("Names a cell may hold"),
     directory_taken_per_hour: gettext("Answers in an hour that a name is taken")}
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, sections: sections())

    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Limits")}
        <:subtitle>{gettext("For the whole platform. A change applies at once.")}</:subtitle>
      </.header>

      <.directory_note address={@managed_by} refusal={@directory_refusal} />

      <.form for={@form} id="limits-form" phx-change="validate" phx-submit="save">
        <fieldset disabled={@managed_by != nil}>
          <.range_sections form={@form} sections={@sections} range={&PlatformLimits.range/1} />
        </fieldset>
        <.form_actions :if={!@managed_by}>
          <.button variant="primary">{gettext("Save")}</.button>
        </.form_actions>
      </.form>
    </Layouts.app>
    """
  end
end
