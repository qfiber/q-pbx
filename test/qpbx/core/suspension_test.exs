defmodule QPBX.Core.SuspensionTest do
  @moduledoc "Suspension (R-1b): a company, or a reseller with its companies: no sign-in, sessions and API keys stop, calls refused but emergency ones; resumed; audited."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.AuditLog
  alias QPBX.Telephony.Admission

  @actor {:system, "test"}

  defp trunk_call(emergency), do: %{e164: "+97221234567", class: "local", emergency: emergency}

  test "a suspended company: no sign-in, no session, no key, only emergency calls" do
    t = tenant_fixture()
    user = user_fixture(t)
    {token, _} = Core.create_session(user)
    {_key, api} = api_key_fixture(%Core.Scope{kind: :tenant, tenant_id: t.id})
    assert {:ok, _, _} = Core.fetch_session(token)
    assert {:ok, _} = Core.authenticate_user(user.email, password())

    {:ok, t} = Core.suspend(t, @actor)
    assert Repo.get_by!(AuditLog, action: "tenant.suspend").target_id == t.id
    assert Core.fetch_session(token) == :error
    assert Core.authenticate_user(user.email, password()) == {:error, :suspended}
    assert Core.authenticate_api_key(api) == {:error, :suspended}

    s = Core.telephony_tenant(t.id)
    assert s.suspended
    assert {:reject, "UNALLOCATED_NUMBER"} = Admission.admit_call(s, :inbound, nil)
    assert {:reject, "OUTGOING_CALL_BARRED"} = Admission.admit_call(s, :internal, nil)
    assert {:reject, _} = Admission.admit_outbound(s, trunk_call(false), "101")
    assert :ok = Admission.admit_call(s, :internal, nil, true)
    assert {:ok, nil} = Admission.admit_outbound(s, trunk_call(true), "101")

    {:ok, t} = Core.resume(t, @actor)
    refute Core.suspended?(t)
    assert {:ok, _} = Core.authenticate_api_key(api)
    refute Core.telephony_tenant(t.id).suspended
  end

  test "a suspended reseller suspends its companies until it is resumed" do
    plan = plan_fixture()
    {:ok, r} = Core.create_reseller(%{name: "R", slug: "rsus", plan_ids: [plan.id]}, @actor)
    t = tenant_fixture(%{plan_id: plan.id})
    {:ok, t} = Core.update_tenant(t, %{reseller_id: r.id}, @actor)
    user = user_fixture(t)
    {token, _} = Core.create_session(user)

    {:ok, r} = Core.suspend(r, @actor)
    assert Core.suspended?(Core.get_tenant!(t.id))
    assert Core.fetch_session(token) == :error
    assert Core.telephony_tenant(t.id).suspended

    # Resuming the company alone leaves it suspended with its reseller.
    {:ok, _} = Core.resume(Core.get_tenant!(t.id), @actor)
    assert Core.suspended?(Core.get_tenant!(t.id))

    {:ok, _} = Core.resume(r, @actor)
    refute Core.suspended?(Core.get_tenant!(t.id))
    assert Repo.get_by!(AuditLog, action: "reseller.resume").target_id == r.id
  end
end
