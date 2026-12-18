defmodule QPBX.Web.Tenant.DeviceProvisioningParts do
  @moduledoc """
  Provisioning on the extension page (`QPBX.Web.Tenant.ExtensionLive`): each device's status
  from its latest config fetch (`QPBX.Provisioning.last_fetches/2`), and how to point a phone at
  this server (the phone's own settings, or DHCP option 66).
  """
  use QPBX.Web, :html

  attr :device, :map, required: true
  attr :fetch, :map, default: nil, doc: "its latest fetch (QPBX.Provisioning.Log), if any"
  attr :tz, :string, required: true

  @doc "A device's provisioning status in a few words (devices without a MAC: a dash)."
  def status(%{device: %{mac: nil}} = assigns) do
    ~H"""
    <span class="text-muted">—</span>
    """
  end

  def status(%{fetch: nil} = assigns) do
    ~H"""
    <span :if={QPBX.Core.provisioning_first_fetch?(@device)} class="text-sm">
      {gettext("Waiting for the phone (until %{date})",
        date: local_time(@device.prov_until, @tz, :date)
      )}
    </span>
    <span :if={!QPBX.Core.provisioning_first_fetch?(@device)} class="text-sm text-warning">
      {gettext("Never fetched; the first-fetch time is over (a new password opens it again)")}
    </span>
    """
  end

  def status(%{fetch: %{result: r}} = assigns) when r in ~w(ok first_fetch) do
    ~H"""
    <div class="text-sm">
      <div class="whitespace-nowrap">
        <.icon name="hero-check-circle" class="size-4 text-success" />
        {gettext("Set up %{time}", time: local_time(@fetch.inserted_at, @tz))}
      </div>
      <div class="text-xs text-muted" dir="ltr">{gettext("from %{ip}", ip: @fetch.ip)}</div>
    </div>
    """
  end

  def status(assigns) do
    ~H"""
    <span class="text-sm text-error">
      {gettext("Refused %{time}: %{why}",
        time: local_time(@fetch.inserted_at, @tz),
        why: reason(@fetch.result)
      )}
    </span>
    """
  end

  defp reason("password_needed"), do: gettext("the phone sent no password")
  defp reason("wrong_password"), do: gettext("the phone sent a wrong password")
  defp reason("no_password"), do: gettext("give the device a new password first")
  defp reason(other), do: other

  attr :prov_url, :string,
    required: true,
    doc: "the config server path, e.g. portal.example.com/prov"

  @doc "How to point a phone at this server."
  def guide(assigns) do
    ~H"""
    <details class="rounded-box border border-base-300 p-4 text-sm" id="provisioning-guide">
      <summary class="cursor-pointer font-medium">
        {gettext(
          "Phones that set themselves up (Grandstream, Yealink, Fanvil, Poly, Cisco, Snom, Unify)"
        )}
      </summary>
      <ol class="mt-3 list-decimal space-y-2 ps-5">
        <li>{gettext("Add the phone as a device with its MAC (on the sticker under the phone).")}</li>
        <li>
          {gettext(
            "On the phone's web page, Maintenance → Upgrade and Provisioning, in the Config File part (not Firmware):"
          )}
          <ul class="mt-1 list-disc ps-5">
            <li>{gettext("Config Upgrade Via: HTTPS")}</li>
            <li>
              {gettext("Config Server Path:")}
              <code class="font-mono" dir="ltr" id="prov-url">{@prov_url}</code>
            </li>
            <li>{gettext("Config server user name and password: leave them empty.")}</li>
          </ul>
          {gettext(
            "Save and Apply, then Provision. The phone sets up its account, voicemail and keys itself."
          )}
        </li>
        <li>
          {gettext(
            "A Yealink: on its web page, Settings → Auto Provision, Server URL (user name and password empty), then Auto Provision Now:"
          )}
          <code class="font-mono" dir="ltr">https://{@prov_url}/</code>
          {gettext(
            "Or register its MAC with Yealink's redirection service (RPS) on that address. A DECT base: one device per handset, each with the base's MAC and its handset number."
          )}
        </li>
        <li>
          {gettext(
            "A Fanvil: on its web page, Auto Provision, server address as below with protocol HTTPS (user name and password empty), or assign its MAC to that address in Fanvil's FDPS:"
          )}
          <code class="font-mono" dir="ltr">https://{@prov_url}</code>
        </li>
        <li>
          {gettext(
            "A Poly: on its web page, Settings → Provisioning Server, Server Type HTTPS and this Server Address (user name and password empty):"
          )}
          <code class="font-mono" dir="ltr">https://{@prov_url}</code>
        </li>
        <li>
          {gettext(
            "A Cisco on multiplatform firmware: on its web page, Voice → Provisioning, Profile Rule set to this address (also for DHCP option 66 or 160):"
          )}
          <code class="font-mono" dir="ltr">https://{@prov_url}/$MA.xml</code>
        </li>
        <li>
          {gettext(
            "A Snom: on its web page, Advanced → Update, Setting URL set to this address, or assign its MAC to it in Snom's SRAPS:"
          )}
          <code class="font-mono" dir="ltr">https://{@prov_url}/</code>
        </li>
        <li>
          {gettext(
            "A Unify OpenStage or OpenScape: in its Admin menu, Network → Update service (DLS), this DLS address with port 443:"
          )}
          <code class="font-mono" dir="ltr">{String.replace_suffix(@prov_url, "/prov", "")}</code>
        </li>
        <li>
          {gettext("Or without touching the phone: set DHCP option 66 on the office router to")}
          <code class="font-mono" dir="ltr">https://{@prov_url}</code>
          {gettext("and reboot or factory-reset the phone.")}
        </li>
      </ol>
      <p class="mt-3 text-muted">
        {gettext(
          "A new MAC may fetch its settings without a password for 7 days; its first settings give the phone its own password, and from then on only that phone can fetch them."
        )}
      </p>
      <p class="mt-2 text-muted">
        {gettext(
          "A phone reset to factory settings has lost that password: give the device a new password first, which allows 7 more days without it."
        )}
      </p>
    </details>
    """
  end

  attr :device, :map, required: true
  attr :extensions, :list, required: true, doc: "the organization's extensions, for the choices"
  attr :number, :string, required: true, doc: "the device's extension number"
  attr :codes, :map, required: true, doc: "the organization's feature codes"
  attr :target, :any, required: true

  @doc """
  A provisioned phone's keys: per key what it watches and dials (an extension, or the phone's own
  queue login or pause) and a label.
  """
  def keys_editor(assigns) do
    queue_keys = [
      {assigns.codes["agent_login"] <> assigns.number, gettext("Queues: log in or out")},
      {assigns.codes["agent_pause"] <> assigns.number, gettext("Queues: pause or go on")}
    ]

    values = Enum.map(assigns.extensions, & &1.number) ++ Enum.map(queue_keys, &elem(&1, 0))

    assigns =
      assign(assigns,
        by_position: Map.new(assigns.device.keys, &{&1.position, &1}),
        queue_keys: queue_keys,
        values: values
      )

    ~H"""
    <form
      id="keys-form"
      phx-submit="save_keys"
      phx-target={@target}
      class="rounded-box border border-base-300 p-4 space-y-3"
    >
      <p class="font-medium">
        {gettext("Keys of %{device}", device: @device.sip_credential.username)}
      </p>
      <p class="text-sm text-muted">
        {gettext(
          "Each key shows whether that extension is free, ringing or on a call; pressing it calls it. A queue key is lit while the agent is logged in, or paused, and pressing it switches. Key 1 stays the phone's line unless you set it."
        )}
      </p>
      <div
        :for={n <- 1..QPBX.Core.DeviceKey.max_position()}
        class="grid grid-cols-[4rem_1fr_1fr] items-center gap-2"
      >
        <span class="text-sm text-muted">{gettext("Key %{n}", n: n)}</span>
        <select name={"keys[#{n}][extension]"} class="select select-sm" id={"key-#{n}-extension"}>
          <option value="">{if n == 1, do: gettext("Line"), else: gettext("None")}</option>
          <option
            :for={e <- @extensions}
            value={e.number}
            selected={@by_position[n] && @by_position[n].extension == e.number}
          >
            {e.number} · {e.name}
          </option>
          <option
            :for={{value, label} <- @queue_keys}
            value={value}
            selected={@by_position[n] && @by_position[n].extension == value}
          >
            {value} · {label}
          </option>
          <%!-- Set through the API, or with a code changed since: kept when saving the others. --%>
          <option
            :if={@by_position[n] && @by_position[n].extension not in @values}
            value={@by_position[n].extension}
            selected
          >
            {@by_position[n].extension}
          </option>
        </select>
        <input
          name={"keys[#{n}][label]"}
          value={@by_position[n] && @by_position[n].label}
          placeholder={gettext("Label (optional)")}
          class="input input-sm"
          maxlength="20"
        />
      </div>
      <div class="flex gap-2">
        <.button variant="primary" class="btn-sm">{gettext("Save keys")}</.button>
        <button type="button" class="btn btn-ghost btn-sm" phx-click="cancel" phx-target={@target}>
          {gettext("Cancel")}
        </button>
      </div>
    </form>
    """
  end
end
