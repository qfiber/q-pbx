defmodule QPBX.Events.FaxReceived do
  @moduledoc """
  A fax arrived in a fax box, or a fax call failed there (`status` "received" or "failed").
  Feeds the `fax.received` webhook. `call_id` is the call's (as in call records). Version 1.
  """
  @enforce_keys [:tenant_id, :fax_id, :status, :at]
  defstruct version: 1,
            # Filled by QPBX.Events.publish/1: the same for every webhook and stream message.
            id: nil,
            tenant_id: nil,
            fax_id: nil,
            fax_box_id: nil,
            status: nil,
            from: nil,
            to: nil,
            remote_station: nil,
            pages: 0,
            result: nil,
            call_id: nil,
            at: nil

  def topic, do: "faxes"
end
