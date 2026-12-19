defmodule QPBX.Telephony.EmergencyTest do
  @moduledoc "What nobody may do to an emergency call, and its recording only when the platform allows it."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Telephony}
  alias QPBX.Telephony.{Cache, Calls}
  alias QPBX.Telephony.Call.{Emergency, Recorder}

  @actor {:system, "test"}

  setup do
    Cache.clear()
    on_exit(&Cache.clear/0)
    %{tenant: tenant_fixture()}
  end

  test "its calls are neither hung up nor transferred, the platform's admins included", %{
    tenant: t
  } do
    tenant = Core.scope_for(user_fixture(t, "tenant_admin"))
    platform = Core.scope_for(platform_admin_fixture())
    [e101, e102] = for _ <- 1..2, do: Ecto.UUID.generate()
    emergency = live_call_fixture(t.id, "101", "100", %{extension_id: e101, emergency: true})
    # Its phone may have joined this one to it.
    added = live_call_fixture(t.id, "102", "101", %{extension_id: e102, rung: [e101]})
    other = live_call_fixture(t.id, "102", "103", %{extension_id: e102})

    for id <- [emergency, added] do
      for scope <- [tenant, platform],
          do: assert({:error, :emergency_call} = Telephony.hangup_call(scope, id, @actor))

      assert {:error, :emergency_call} = Telephony.transfer_call(tenant, id, "103", @actor)
    end

    # No FreeSWITCH here to take it, but not refused.
    assert {:error, reason} = Telephony.hangup_call(tenant, other, @actor)
    assert reason != :emergency_call
    end_live_call(emergency)
  end

  test "recorded only when the platform allows it; the company's other calls as always", %{
    tenant: t
  } do
    plan = Core.get_plan!(t.plan_id)

    {:ok, _} =
      Core.update_plan(
        plan,
        %{features: Map.put(plan.features || %{}, "recording", true)},
        @actor
      )

    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, _} = Core.set_recording_policy(scope, "tenant", nil, "always", @actor)
    Cache.clear()

    ext = Ecto.UUID.generate()
    call = %{tenant_id: t.id, caller_ext: nil, rung: [], emergency: false, rec: nil}
    mode = &Recorder.prepare(&1, &2).rec.mode
    assert mode.(call, %{}) == "always"
    assert mode.(%{call | emergency: true}, %{}) == "never"

    # Another call of an extension on an emergency call.
    {:ok, _} = Calls.mark_emergency(ext)
    assert mode.(call, %{ext_id: ext}) == "never"
    assert mode.(%{call | caller_ext: %{id: ext}}, %{}) == "never"
    assert mode.(call, %{ext_id: Ecto.UUID.generate()}) == "always"
    refute MapSet.member?(Calls.in_use(), {:emergency, ext})

    {:ok, _} = Core.update_platform_settings(%{record_emergency_calls: true}, @actor)
    # Dropped from memory by the change (the cache is its own process).
    :sys.get_state(Cache)
    assert mode.(%{call | emergency: true}, %{}) == "always"
  end

  test "the service calling back is one too, once", %{tenant: t} do
    ext = Ecto.UUID.generate()
    call = %{tenant_id: t.id, emergency: false, path: [%{type: "emergency_callback"}]}
    assert Emergency.callback(%{call | path: []}, %{ext_id: ext}).emergency == false
    refute Calls.on_emergency?([ext])
    assert Emergency.callback(call, %{ext_id: ext}).emergency
    assert Calls.on_emergency?([nil, ext])
  end
end
