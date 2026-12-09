defmodule QPBX.Edge.PresenceTest do
  use ExUnit.Case, async: true
  alias QPBX.Edge.Presence
  alias QPBX.Events.CallState

  test "a call state becomes a pua_json dialog update for the extension" do
    e = %CallState{
      tenant_id: "t",
      domain: "acme.pbx.test",
      extension: "102",
      peer: "101",
      call_id: "c-102",
      state: "early",
      direction: "recipient",
      at: DateTime.utc_now()
    }

    assert %{
             "Event-Package" => "dialog",
             "From" => "sip:102@acme.pbx.test",
             "From-User" => "102",
             "To" => "sip:101@acme.pbx.test",
             "Call-ID" => "c-102",
             "State" => "early",
             "Direction" => "recipient",
             "Expires" => "3600"
           } = Presence.dialog(e)

    assert %{"State" => "terminated", "Expires" => "1", "To-User" => "102"} =
             Presence.dialog(%{e | state: "terminated", peer: nil})
  end

  test "voicemail light: no messages, or messages waiting" do
    assert %{
             "Event-Package" => "message-summary",
             "Messages-Waiting" => "no",
             "Message-Account" => "sip:101@acme.pbx.test"
           } =
             Presence.mwi("101", "acme.pbx.test")

    assert %{"Messages-Waiting" => "yes", "Messages-New" => "2"} =
             Presence.mwi("101", "acme.pbx.test", 2, 5)
  end

  test "a queue agent's lamp: lit, or off" do
    assert %{
             "Event-Package" => "dialog",
             "From" => "sip:*45101@acme.pbx.test",
             "State" => "confirmed",
             "Expires" => "600"
           } = on = Presence.agent_lamp({"*45101", "acme.pbx.test", true})

    # The same dialog, ended.
    assert %{"State" => "terminated", "Expires" => "1", "Call-ID" => id} =
             Presence.agent_lamp({"*45101", "acme.pbx.test", false})

    assert id == on["Call-ID"]
  end

  test "a burst of extension changes in a tenant is one round of voicemail lights" do
    {:ok, pid} = GenServer.start_link(Presence, [])

    change =
      {:event,
       %QPBX.Events.ConfigChanged{kind: "extensions", tenant_id: "t1", at: DateTime.utc_now()}}

    for _ <- 1..500, do: send(pid, change)

    send(
      pid,
      {:event,
       %QPBX.Events.ConfigChanged{kind: "extensions", tenant_id: "t2", at: DateTime.utc_now()}}
    )

    # One pending round per tenant (the process also hears other tests' changes on the bus).
    assert MapSet.subset?(MapSet.new(["t1", "t2"]), :sys.get_state(pid).pending)
    GenServer.stop(pid)
  end
end
