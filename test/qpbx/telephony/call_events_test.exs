defmodule QPBX.Telephony.CallEventsTest do
  @moduledoc "call.ringing for a dial after the caller is answered (an IVR, a greeting)."
  use ExUnit.Case, async: false
  alias QPBX.Events.CallEvent
  alias QPBX.Telephony.Call.Events

  defp state(up) do
    %{
      tenant_id: Ecto.UUID.generate(),
      call: %{uuid: "c1", caller: "+97221234567", caller_name: nil, destination: "036000000"},
      caller_ext: nil,
      direction: "inbound",
      ringing: false,
      rung: [],
      up: up,
      action: %{op: :dial, ring_exts: %{"201" => "e1", "202" => "e2"}}
    }
  end

  test "after an IVR answered the caller, a dial's ringing goes out when it starts, once" do
    QPBX.Events.subscribe(CallEvent)
    s = Events.dialing(state(true))
    assert_receive {:event, %CallEvent{type: "ringing", call_id: "c1", target: %{type: "other"}}}
    # FreeSWITCH's progress later (if any) is the same ringing.
    _ = Events.ringing(s)
    refute_receive {:event, %CallEvent{type: "ringing"}}, 50
  end

  test "a caller not answered yet: ringing waits for FreeSWITCH's progress" do
    QPBX.Events.subscribe(CallEvent)
    s = Events.dialing(state(false))
    refute_receive {:event, %CallEvent{}}, 50
    _ = Events.ringing(s)
    assert_receive {:event, %CallEvent{type: "ringing"}}
  end
end
