defmodule QPBX.Events.CallQuality do
  @moduledoc """
  A call leg's audio was poor, as FreeSWITCH measured it from RTP and RTCP (loss of 3% or more,
  or MOS under 3.6: `QPBX.Telephony.Diagnosis.poor_audio?/1`), published when its call record is
  stored. `trunk_id` when the leg was with a carrier. Version 1.
  """
  @enforce_keys [:tenant_id, :call_id, :at]
  defstruct version: 1,
            # Filled by QPBX.Events.publish/1: the same for every webhook and stream message.
            id: nil,
            tenant_id: nil,
            call_id: nil,
            leg: nil,
            trunk_id: nil,
            mos: nil,
            loss_pct: nil,
            at: nil

  def topic, do: "call_quality"
end
