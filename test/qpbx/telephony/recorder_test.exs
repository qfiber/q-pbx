defmodule QPBX.Telephony.RecorderTest do
  @moduledoc "What the other party hears first is recorded when the call may be one always recorded (#99)."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Telephony.Cache
  alias QPBX.Telephony.Call.{Limits, Recorder}

  @actor {:system, "test"}

  setup do
    Cache.clear()
    on_exit(&Cache.clear/0)
    t = tenant_fixture()
    plan = Core.get_plan!(t.plan_id)
    features = Map.put(plan.features || %{}, "recording", true)
    {:ok, _} = Core.update_plan(plan, %{features: features}, @actor)
    s = Core.scope_for(user_fixture(t, "tenant_admin"))
    call = %{tenant_id: t.id, caller_ext: nil, rung: [], emergency: false, rec: nil, action: nil}
    %{s: s, call: call}
  end

  defp policy(s, type, id, mode) do
    {:ok, _} = Core.set_recording_policy(s, type, id, mode, @actor)
    Cache.clear()
  end

  test "an announcement: when some rule records every call, but no emergency call", %{
    s: s,
    call: call
  } do
    assert {[], ^call} = Recorder.announcement(call)
    policy(s, "tenant", nil, "on_demand")
    assert {[], ^call} = Recorder.announcement(call)

    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "A"}, @actor)
    policy(s, "extension", ext.id, "always")
    assert {[{"record_session", path}], %{rec: rec}} = Recorder.announcement(call)
    assert %{playing: ^path, heard: [^path], current: nil} = rec
    assert {[], _} = Recorder.announcement(%{call | emergency: true})
  end

  test "a message to the called party: the dial's own rule; each leg its own file", %{
    s: s,
    call: call
  } do
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "A"}, @actor)
    policy(s, "extension", ext.id, "always")
    refute Recorder.recorded?(call, %{trunk_call: %{}})
    from_101 = %{call | caller_ext: %{id: ext.id}}
    assert Recorder.recorded?(from_101, %{trunk_call: %{}})
    refute Recorder.recorded?(%{from_101 | emergency: true}, %{trunk_call: %{}})

    # Transferred while it is recorded: whoever is called next is recorded too.
    under_way = %{call | rec: %{current: %{path: "x"}}}
    assert Recorder.recorded?(under_way, %{trunk_call: %{}})
    refute Recorder.recorded?(%{under_way | emergency: true}, %{trunk_call: %{}})

    {one, s1} = Recorder.answered_leg(from_101)
    {two, s2} = Recorder.answered_leg(s1)
    assert one != two and length(s2.rec.legs) == 2
    # Beside the minutes' cap, not instead of it.
    capped = Limits.limit_duration(%{dial: "[a=1" <> one <> ",qpbx_class=mobile]x"}, 60).dial
    assert capped =~ ",execute_on_answer='sched_hangup +60 ALLOTTED_TIMEOUT'"
    assert capped =~ ",execute_on_answer_heard=record_session:"
  end
end
