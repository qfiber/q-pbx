defmodule QPBX.Web.Tenant.RegistrationsLive do
  @moduledoc """
  Tenant admin: an extension's devices and their registration history
  (`/app/extensions/:id/registrations`, `QPBX.Telephony.device_registrations/2`): each
  device's state in a sentence, then its attempts (time, address, result, phone model) with
  what to do about a failure. An attempt Q-PBX did not answer is checked against the bans.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.DiagnosisText

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    scope = socket.assigns.current_scope
    ext = Core.get_extension!(scope, id)
    banned = MapSet.new(QPBX.Edge.list_bans(), & &1.ip)
    tenant = socket.assigns.current_account.tenant
    # Kamailio's live table: a phone it dropped for not answering its keep-alives still looks
    # registered by its REGISTER history. shortcut: an empty list (also when Kamailio does not
    # answer) is taken as no news; ask Kamailio per device if that ever misleads.
    live = MapSet.new(QPBX.Edge.registered_devices())

    devices =
      for d <- ext.devices do
        reg = QPBX.Telephony.device_registrations(scope, d.sip_credential.username)
        {d, live_state(reg, {d.sip_credential.username, tenant.sip_domain}, live)}
      end

    {:ok,
     assign(socket,
       page_title: gettext("Registrations"),
       ext: ext,
       devices: devices,
       banned: banned,
       tz: socket.assigns.current_account.tenant.timezone
     )}
  end

  defp live_state(%{state: %{state: :registered}} = reg, device, live) do
    if MapSet.size(live) > 0 and not MapSet.member?(live, device),
      do: %{reg | state: %{state: :not_answering}},
      else: reg
  end

  defp live_state(reg, _device, _live), do: reg

  defp banned?(banned, from), do: MapSet.member?(banned, from |> String.split(":") |> hd())

  defp reg_tone(%{state: :registered}), do: "bg-ok-pale text-success"
  defp reg_tone(%{state: :unknown}), do: "bg-base-200"
  defp reg_tone(_), do: "bg-error/10 text-error"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Registrations of %{number} %{name}", number: @ext.number, name: @ext.name)}
        <:subtitle>
          {gettext("When each device logged in, from where, and why an attempt failed.")}
        </:subtitle>
        <:actions>
          <.link navigate={~p"/app/extensions/#{@ext.id}"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("Extension")}
          </.link>
        </:actions>
      </.header>

      <p :if={@devices == []} class="text-sm text-muted">
        {gettext("This extension has no devices.")}
      </p>

      <section
        :for={{d, reg} <- @devices}
        class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-4 space-y-3 mb-4"
        id={"device-#{d.id}"}
      >
        <div class="flex flex-wrap items-baseline gap-2">
          <h2 class="font-semibold">
            {if d.label == "", do: d.sip_credential.username, else: d.label}
          </h2>
          <span class="text-xs text-muted font-mono" dir="ltr">{d.sip_credential.username}</span>
        </div>
        <p class={["rounded-[10px] p-3 text-sm", reg_tone(reg.state)]} id={"state-#{d.id}"}>
          {DiagnosisText.state(reg.state, @tz, @brand.name)}
        </p>
        <table :if={reg.attempts != []} class="table table-sm">
          <thead>
            <tr>
              <th>{gettext("When")}</th>
              <th>{gettext("From")}</th>
              <th>{gettext("Result")}</th>
              <th class="hidden md:table-cell">{gettext("Device")}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={a <- reg.attempts}>
              <td class="tabular-nums whitespace-nowrap">
                {local_time(a.at, @tz, :seconds)}
              </td>
              <td class="font-mono text-xs" dir="ltr">{a.from}</td>
              <td>
                <span class={
                  if a.result in [:registered, :unregistered], do: "text-success", else: "text-error"
                }>
                  {DiagnosisText.result(a.result)}
                </span>
                <span :if={a.result == :registered and a.expires} class="text-xs text-muted">
                  · {gettext("for %{seconds} s", seconds: a.expires)}
                </span>
                <p
                  :if={DiagnosisText.advice(a.result, banned?(@banned, a.from), @brand.name)}
                  class="text-xs text-muted mt-1"
                >
                  {DiagnosisText.advice(a.result, banned?(@banned, a.from), @brand.name)}
                </p>
              </td>
              <td class="hidden md:table-cell text-xs text-muted">{a.user_agent}</td>
            </tr>
          </tbody>
        </table>
      </section>
    </Layouts.app>
    """
  end
end
