defmodule QPBX.Telephony.ListenTest do
  @moduledoc "Listen, whisper and barge-in (#51): the channel found, the applications, the other server's leg."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Telephony.Call.Emergency
  alias QPBX.Telephony.{Dialplan, Listen}

  setup do
    t = tenant_fixture()
    %{tid: t.id}
  end

  test "the channel of the extension's call: one it placed and answered", %{
    tid: tid
  } do
    ext = Ecto.UUID.generate()
    a = %{ext_id: ext, number: "101"}
    placed = live_call_fixture(tid, "101", "0501234567", %{extension_id: ext, media: "10.0.0.2"})
    assert {^placed, "10.0.0.2", ^placed} = Listen.target(tid, a, Ecto.UUID.generate())
    # Not the supervisor's own call.
    assert Listen.target(tid, a, placed) == nil
    # Another company's extension 101 is not found.
    assert Listen.target(tenant_fixture().id, a, nil) == nil
    end_live_call(placed)

    ringing = live_call_fixture(tid, "101", "102", %{extension_id: ext, answered: false})
    assert Listen.target(tid, a, nil) == nil
    end_live_call(ringing)
    # The leg ringing an extension is found by its qpbx_callee, asked of FreeSWITCH: the lab's
    # listen.py.
  end

  test "never an emergency call, nor another call of someone on one; a listener is cut off", %{
    tid: tid
  } do
    [e101, e102, e103] = for _ <- 1..3, do: Ecto.UUID.generate()
    find = &Listen.target(tid, %{ext_id: &1, number: &2}, nil)
    added = live_call_fixture(tid, "101", "102", %{extension_id: e101, rung: [e102]})
    other = live_call_fixture(tid, "103", "104", %{extension_id: e103})
    assert {^added, _, _} = find.(e101, "101")

    # Ringing already counts: the listener must be gone before the service answers.
    live_call_fixture(tid, "101", "100", %{extension_id: e101, emergency: true, answered: false})
    assert find.(e101, "101") == nil
    assert {^other, _, _} = find.(e103, "103")

    # Asked of FreeSWITCH, which is not there: the audit says whose listening was ended.
    heard = live_call_fixture(tid, "104", "*30101", %{listening: added})
    live_call_fixture(tid, "104", "*30103", %{listening: other})
    Emergency.protect(tid)

    assert [%{changes: %{"supervisor_call" => ^heard}}] =
             Enum.filter(
               QPBX.Core.list_audit_logs(tenant_id: tid),
               &(&1.action == "call.listen_ended")
             )
  end

  test "the eavesdrop here in each mode, or a leg to the server the call is on" do
    uuid = Ecto.UUID.generate()
    here = Listen.apps(uuid, "10.0.0.1", "10.0.0.1", "listen")
    assert {"eavesdrop", uuid} in here
    assert {"set", "eavesdrop_enable_dtmf=true"} in here
    refute Enum.any?(here, &match?({"set", "eavesdrop_whisper" <> _}, &1))
    assert {"set", "eavesdrop_whisper_bleg=true"} in Listen.apps(uuid, nil, "x", "whisper")
    barge = Listen.apps(uuid, nil, "x", "barge")

    assert {"set", "eavesdrop_whisper_aleg=true"} in barge and
             {"set", "eavesdrop_whisper_bleg=true"} in barge

    leg = "{sip_h_X-QPBX-Eavesdrop=#{uuid};whisper}sofia/qpbx/eavesdrop@10.0.0.2:5080"
    assert [{"bridge", ^leg}, _] = Listen.apps(uuid, "10.0.0.2", "10.0.0.1", "whisper")
  end

  test "the other server's dialplan runs it; anything else is parked" do
    uuid = Ecto.UUID.generate()
    req = &%{"variable_sip_h_X-QPBX-Eavesdrop" => &1}
    xml = Dialplan.xml(req.("#{uuid};barge"))
    assert xml =~ ~s(application="eavesdrop" data="#{uuid}")
    assert xml =~ ~s(data="qpbx_room_leg=true")

    for bad <- ["#{uuid};spy", "nope;listen", "#{uuid}\"/><x;listen", ""],
        do: assert(Dialplan.xml(req.(bad)) =~ ~s(application="park"))
  end
end
