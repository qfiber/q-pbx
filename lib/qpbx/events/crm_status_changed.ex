defmodule QPBX.Events.CrmStatusChanged do
  @moduledoc """
  A company's CRM connection paused (`status` "paused": its key refused, or a call failed every
  try; `reason` says why) or working again ("working": saved again or removed). Feeds the
  "CRM connection paused" alert. Version 1.
  """
  @enforce_keys [:tenant_id, :provider, :status, :at]
  defstruct version: 1, tenant_id: nil, provider: nil, status: nil, reason: nil, at: nil

  def topic, do: "crm"
end
