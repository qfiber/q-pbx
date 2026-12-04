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
        date: local_time(@device.prov_until, @tz, "%Y-%m-%d")
      )}
    </span>
    <span :if={!QPBX.Core.provisioning_first_fetch?(@device)} class="text-sm text-warning">
      {gettext("Never fetched; the first-fetch time is over (a new password opens it again)")}
    </span>
    """
  end

  def status(%{fetch: %{result: r}} = assigns) when r in ~w(ok first_fetch) do
    ~H"""
    <span class="text-sm">
      <.icon name="hero-check-circle" class="size-4 text-success" />
      {gettext("Set up %{time} from %{ip}",
        time: local_time(@fetch.inserted_at, @tz),
        ip: @fetch.ip
      )}
    </span>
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
        {gettext("Phones that set themselves up (Grandstream)")}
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
    </details>
    """
  end
end
