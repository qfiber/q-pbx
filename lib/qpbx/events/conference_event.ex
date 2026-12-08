defmodule QPBX.Events.ConferenceEvent do
  @moduledoc """
  Something happened in a live conference room (FreeSWITCH's `conference::maintenance`,
  `QPBX.Telephony.Rooms`). `type` is the webhook's name without the `conference.` prefix:
  `joined`, `left` (also when removed), `muted`, `unmuted` (a member: `member_id`, FreeSWITCH's
  number for it in the room, `call_id` its channel, `number`, `name`, `moderator`), `locked`,
  `unlocked` (the room). A recording of the room arrives as `recording.ready`. Version 1.
  """
  @types ~w(joined left muted unmuted locked unlocked)

  @enforce_keys [:type, :tenant_id, :conference_id, :at]
  defstruct version: 1,
            # Filled by QPBX.Events.publish/1: the same for every webhook and stream message.
            id: nil,
            type: nil,
            tenant_id: nil,
            conference_id: nil,
            member_id: nil,
            call_id: nil,
            number: nil,
            name: nil,
            moderator: false,
            at: nil

  def types, do: @types
  def topic, do: "conferences"
end
