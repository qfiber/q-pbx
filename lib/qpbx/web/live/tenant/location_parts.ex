defmodule QPBX.Web.Tenant.LocationParts do
  @moduledoc """
  A device's location (#58), on an extension's devices and on a user's own: where it is now and
  why (`now_of/1`, loaded with the page's data so it re-renders), and a list to set its own. The list sends `set_location` with `device` and `location_id`
  (empty: none of its own) to `target`.
  """
  use QPBX.Web, :html
  alias QPBX.Core

  @doc "Where each device is now, by id (`QPBX.Core.device_location/1`), for `now`."
  def now_of(devices), do: Map.new(devices, &{&1.id, Core.device_location(&1)})

  attr :device, :map, required: true
  attr :now, :any, required: true, doc: "its entry in `now_of/1`"
  attr :locations, :list, required: true
  attr :target, :any, default: nil
  attr :label, :string, default: nil

  def device_location(assigns) do
    ~H"""
    <div id={"location-#{@device.id}"} class="space-y-1">
      <form phx-change="set_location" phx-target={@target} id={"location-form-#{@device.id}"}>
        <input type="hidden" name="device" value={@device.id} />
        <select
          name="location_id"
          class="select select-sm"
          aria-label={@label || gettext("Location")}
        >
          <option value="">{gettext("Not set here")}</option>
          <option :for={l <- @locations} value={l.id} selected={l.id == @device.location_id}>
            {l.name}
          </option>
        </select>
      </form>
      <span :if={elem(@now, 0)} class="block text-xs text-muted" id={"location-now-#{@device.id}"}>
        {now(@now)}
      </span>
    </div>
    """
  end

  defp now({l, :network}), do: gettext("Now at %{name} (office network)", name: l.name)
  defp now({l, :device}), do: gettext("Now at %{name}", name: l.name)
  defp now({l, :extension}), do: gettext("Now at %{name} (the extension's)", name: l.name)
  defp now({l, :default}), do: gettext("Now at %{name} (the default)", name: l.name)

  @doc "A flash message for the result of setting a device's location."
  def result({:ok, _}), do: {:info, gettext("Location saved.")}
  def result(_), do: {:error, gettext("That location cannot be set here.")}
end
