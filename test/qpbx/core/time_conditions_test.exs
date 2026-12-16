defmodule QPBX.Core.TimeConditionsTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  setup do
    s = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "A"}, @actor)
    %{s: s, ext: ext}
  end

  test "a condition with rules and destinations; the code toggles closed now", %{s: s, ext: ext} do
    assert {:ok, tc} =
             Core.create_time_condition(
               s,
               %{
                 "name" => "Office hours",
                 "code" => "1",
                 "rules" => %{"0" => %{"days" => ["7", "1"], "from" => "09:00", "to" => "17:00"}},
                 "open_type" => "extension",
                 "open_id" => ext.id,
                 "closed_type" => "voicemail",
                 "closed_id" => ext.id
               },
               @actor
             )

    assert [%{days: [7, 1], from: "09:00"}] = tc.rules
    assert {:ok, %{override: "closed"}} = Core.toggle_time_condition(s, 1, @actor)
    assert {:ok, %{override: nil}} = Core.toggle_time_condition(s, 1, @actor)
    assert {:error, :not_found} = Core.toggle_time_condition(s, 2, @actor)

    assert {:ok, %{override: "open"}} = Core.set_time_condition_override(s, tc, "open", @actor)

    assert {:error, cs} =
             Core.update_time_condition(
               s,
               tc,
               %{"rules" => %{"0" => %{"days" => [], "from" => "9", "to" => "17:00"}}},
               @actor
             )

    assert %{rules: [%{days: [_], from: [_]}]} = errors_on(cs)

    assert {:error, cs} = Core.create_time_condition(s, %{name: "Other", code: 1}, @actor)
    assert errors_on(cs)[:code]
    assert {:ok, _} = Core.delete_time_condition(s, tc, @actor)
  end

  test "destinations must be the tenant's; a number can point at a condition", %{s: s} do
    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    {:ok, foreign} = Core.create_extension(other, %{number: "101", name: "X"}, @actor)

    assert {:error, cs} =
             Core.create_time_condition(
               s,
               %{name: "T", open_type: "extension", open_id: foreign.id},
               @actor
             )

    assert errors_on(cs)[:open_id]

    {:ok, tc} = Core.create_time_condition(s, %{name: "T"}, @actor)
    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.51"}]},
        @actor
      )

    {:ok, did} =
      Core.create_did(
        p,
        %{number: "+97221238888", trunk_id: trunk.id, tenant_id: Core.my_tenant(s).id},
        @actor
      )

    assert {:ok, %{destination_type: "time_condition"}} =
             Core.set_did_destination(
               s,
               Core.get_did!(s, did.id),
               %{destination_type: "time_condition", destination_id: tc.id},
               @actor
             )
  end

  test "holidays: one day or a range, never ending before they start", %{s: s} do
    assert {:ok, %{ends_on: ~D[2026-09-12]}} =
             Core.create_holiday(s, %{name: "Rosh Hashana", starts_on: "2026-09-12"}, @actor)

    assert {:error, cs} =
             Core.create_holiday(
               s,
               %{name: "Bad", starts_on: "2026-09-12", ends_on: "2026-09-10"},
               @actor
             )

    assert errors_on(cs)[:ends_on]
    assert [h] = Core.list_holidays(s)
    assert {:ok, _} = Core.delete_holiday(s, h.id, @actor)
    assert {:error, :not_found} = Core.delete_holiday(s, h.id, @actor)
  end

  test "the last of a list removed in its form is gone: open hours, menu keys" do
    scope = %QPBX.Core.Scope{kind: :tenant, tenant_id: QPBX.Fixtures.tenant_fixture().id}
    actor = {:system, "test"}
    rules = %{"0" => %{"days" => ["1"], "from" => "09:00", "to" => "10:00"}}
    {:ok, tc} = QPBX.Core.create_time_condition(scope, %{"name" => "A", "rules" => rules}, actor)
    keys = %{"0" => %{"key" => "1", "type" => "hangup"}}
    {:ok, ivr} = QPBX.Core.create_ivr(scope, %{"name" => "A", "options" => keys}, actor)

    for empty <- [%{}, nil] do
      {:ok, _} = QPBX.Core.update_time_condition(scope, tc, %{"rules" => empty || %{}}, actor)
      {:ok, _} = QPBX.Core.update_ivr(scope, ivr, %{"options" => empty || []}, actor)
    end

    assert QPBX.Core.get_time_condition!(scope, tc.id).rules == []
    assert QPBX.Core.get_ivr!(scope, ivr.id).options == []
  end
end
