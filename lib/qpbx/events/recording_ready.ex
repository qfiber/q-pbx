defmodule QPBX.Events.RecordingReady do
  @moduledoc """
  A call's recording is stored and can be played. Feeds the `recording.ready` webhook.
  `call_id` is the call's (as in `call.*` events and call records). Version 1.
  """
  @enforce_keys [:tenant_id, :recording_id, :call_id, :at]
  defstruct version: 1,
            # Filled by QPBX.Events.publish/1: the same for every webhook and stream message.
            id: nil,
            tenant_id: nil,
            recording_id: nil,
            call_id: nil,
            from: nil,
            to: nil,
            duration: 0,
            at: nil

  def topic, do: "recordings"
end
