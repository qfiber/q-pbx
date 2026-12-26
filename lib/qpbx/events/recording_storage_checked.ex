defmodule QPBX.Events.RecordingStorageChecked do
  @moduledoc """
  How full a company's recording storage is, after a recording was stored or removed and once a
  night. `near`: the platform's `recording_storage_percent` of its plan's storage is used; `full`:
  what must be kept (`min_days`, the days recordings are kept at least, or nil) does not fit, by
  `over_bytes`. Each `yes`, `almost` (a little under: an open alert stays) or `no`. Feeds the
  `recording_storage` alerts. Version 1.
  """
  @enforce_keys [:tenant_id, :near, :full, :at]
  defstruct version: 1,
            tenant_id: nil,
            tenant_name: nil,
            near: nil,
            full: nil,
            used_bytes: 0,
            over_bytes: 0,
            limit_bytes: nil,
            min_days: nil,
            at: nil

  def topic, do: "recording_storage"
end
