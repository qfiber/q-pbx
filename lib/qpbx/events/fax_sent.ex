defmodule QPBX.Events.FaxSent do
  @moduledoc """
  A fax was sent, or given up after its tries (`status` "sent" or "failed"). Feeds the
  `fax.sent` and `fax.failed` webhooks. Version 1.
  """
  @enforce_keys [:tenant_id, :fax_id, :status, :at]
  defstruct version: 1,
            # Filled by QPBX.Events.publish/1: the same for every webhook and stream message.
            id: nil,
            tenant_id: nil,
            fax_id: nil,
            fax_box_id: nil,
            status: nil,
            to: nil,
            pages: 0,
            attempts: 0,
            result: nil,
            at: nil

  def topic, do: "faxes"
end
