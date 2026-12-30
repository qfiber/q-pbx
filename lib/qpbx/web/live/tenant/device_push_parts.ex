defmodule QPBX.Web.Tenant.DevicePushParts do
  @moduledoc """
  A device's UnifiedPush address (#28) on `QPBX.Web.Tenant.ExtensionDevices`: the form where the
  address the Meow app copies is pasted, or removed. The address itself is never shown again.
  """
  use QPBX.Web, :html

  attr :device, :map, required: true
  attr :error, :string, default: nil
  attr :target, :any, required: true

  def editor(assigns) do
    ~H"""
    <form
      id="push-form"
      phx-submit="save_push"
      phx-target={@target}
      class="rounded-box border border-base-300 p-4 space-y-3"
    >
      <p class="font-medium">
        {gettext("UnifiedPush for %{device}", device: @device.sip_credential.username)}
      </p>
      <p class="text-sm text-muted">
        {gettext(
          "In the Meow app: Settings, Waking up for calls, choose UnifiedPush, then tap Push address for your PBX to copy it, and paste it here. Calls then wake the phone straight from this server. Saving it also turns on waking for this extension."
        )}
      </p>
      <p class="text-sm text-muted" id="push-novadialer">
        {gettext(
          "In NovaDialer: in the settings of Push Wake-Up, choose UnifiedPush, turn on Encrypted Web Push and save. Then tap Copy URL on the Push Wake-Up card (it copies the keys too) and paste it here."
        )}
      </p>
      <p :if={QPBX.Core.device_push?(@device)} class="text-sm" id="push-set">
        <.chip tone={:ok}>{gettext("Address saved")}</.chip>
        {gettext("Paste a new one to replace it.")}
      </p>
      <textarea
        name="push"
        id="push-address"
        rows="4"
        class="textarea w-full font-mono text-xs"
        dir="ltr"
        placeholder='{"endpoint":"https://…","keys":{"p256dh":"…","auth":"…"}}'
        aria-label={gettext("Push address")}
      ></textarea>
      <p :if={@error} class="text-sm text-error" id="push-error">{@error}</p>
      <div class="flex flex-wrap gap-2">
        <.button variant="primary">{gettext("Save")}</.button>
        <.button
          :if={QPBX.Core.device_push?(@device)}
          type="button"
          phx-click="remove_push"
          phx-target={@target}
          id="push-remove"
          class="btn btn-error btn-outline"
        >
          {gettext("Remove")}
        </.button>
        <.button type="button" phx-click="cancel" phx-target={@target} class="btn btn-ghost">
          {gettext("Cancel")}
        </.button>
      </div>
    </form>
    """
  end
end
