defmodule QPBX.Events.CallEvent do
  @moduledoc """
  A step in a call, published by its call process in order. `type` is the webhook's name
  without the `call.` prefix:

  - `started`: routed (`direction` internal, inbound or outbound; `from`, `to`)
  - `ringing`: the target is ringing (`target`)
  - `answered`: connected to the target (`target`)
  - `transferred`: moved to a new destination (`target`; `to` is the new number)
  - `parked`: parked in `slot` (call parking); `retrieved`: taken back from `slot`
  - `ended`: hung up (`disposition` answered, voicemail, busy, no_answer or failed; `cause`,
    `duration` and `billsec` in seconds)
  - `missed`: ended without being answered while it rang extensions (`extension_ids`), after
    `ended`
  - `emergency`: a phone called an emergency number (`to`, the number dialled; #59), when it
    goes out: `location` (where the phone is, `%{id, name, address, latitude, longitude,
    source}`, or nil) and `callback_number` (the location's, else the number the call shows)

  `call_id` is the caller's channel (the same for every step); `target` is
  `%{type: "extension", extension_id, number}`, `%{type: "external", number}` (E.164) or
  `%{type: "other"}`. `extension_id` is the calling extension, when a phone called. Version 1.
  """
  @types ~w(started ringing answered transferred parked retrieved ended missed emergency)

  @enforce_keys [:type, :tenant_id, :call_id, :at]
  defstruct version: 1,
            # Filled by QPBX.Events.publish/1: the same for every webhook and stream message.
            id: nil,
            type: nil,
            tenant_id: nil,
            call_id: nil,
            direction: nil,
            from: nil,
            from_name: nil,
            to: nil,
            extension_id: nil,
            target: nil,
            disposition: nil,
            cause: nil,
            duration: nil,
            billsec: nil,
            extension_ids: [],
            slot: nil,
            location: nil,
            callback_number: nil,
            at: nil

  def types, do: @types
  def topic, do: "calls"
end
