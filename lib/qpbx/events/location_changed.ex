defmodule QPBX.Events.LocationChanged do
  @moduledoc """
  A company's location changed (`QPBX.Core.Locations`, #58), or where an extension or a device
  is: `change` is `created`, `updated` or `deleted` (the location itself), `extension` (an
  extension's location set or cleared, `extension_id`), or `device` (a device's location set,
  by hand or by the office network it registered from, `device_id`). `location_id` is the new
  one (nil once cleared). Webhook `location.changed`. Version 1.
  """
  @enforce_keys [:tenant_id, :change, :at]
  defstruct version: 1,
            id: nil,
            tenant_id: nil,
            change: nil,
            location_id: nil,
            extension_id: nil,
            device_id: nil,
            at: nil

  def topic, do: "locations"
end
