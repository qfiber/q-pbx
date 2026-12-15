defmodule QPBX.Web.CallFlowTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Web.CallFlow

  @actor {:system, "test"}

  setup do
    t = tenant_fixture()
    s = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "Dana"}, @actor)
    {:ok, rg} = Core.create_ring_group(s, %{name: "Sales"}, @actor)
    {:ok, ivr} = Core.create_ivr(s, %{name: "Main"}, @actor)

    {:ok, ivr} =
      Core.update_ivr(
        s,
        ivr,
        %{
          options: [
            %{key: "1", type: "ring_group", id: rg.id},
            %{key: "9", type: "ivr", id: ivr.id}
          ]
        },
        @actor
      )

    {:ok, tc} =
      Core.create_time_condition(
        s,
        %{
          name: "Office",
          open_type: "ivr",
          open_id: ivr.id,
          closed_type: "voicemail",
          closed_id: ext.id
        },
        @actor
      )

    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.77"}]},
        @actor
      )

    {:ok, did} =
      Core.create_did(p, %{number: "+97221230000", trunk_id: trunk.id, tenant_id: t.id}, @actor)

    {:ok, did} =
      Core.set_did_destination(
        s,
        Core.get_did!(s, did.id),
        %{destination_type: "time_condition", destination_id: tc.id},
        @actor
      )

    %{s: s, ext: ext, rg: rg, ivr: ivr, tc: tc, did: did}
  end

  test "the tree: number, time condition, IVR keys, a menu back to itself shown once", c do
    tree = CallFlow.tree(c.did, CallFlow.data(c.s))
    [%{node: %{kind: "time_condition", slots: [open, closed]}}] = tree.slots
    assert %{node: %{kind: "voicemail", label: "Voicemail of \u2068101 Dana\u2069"}} = closed
    %{node: %{kind: "ivr", slots: slots}} = open

    assert [
             {"ivr_key", _, "1"},
             {"ivr_key", _, "9"},
             {"ivr_add", _},
             {"ivr_timeout", _},
             {"ivr_invalid", _}
           ] =
             Enum.map(slots, & &1.ref)

    assert %{node: %{kind: "ring_group", slots: [%{ref: {"rg_no_answer", _}}]}} =
             Enum.at(slots, 0)

    assert %{node: %{kind: "loop", label: "Main"}} = Enum.at(slots, 1)
  end

  test "changes go through Core: number, open/closed, keys added and removed, nobody answers",
       c do
    assert :ok =
             CallFlow.assign(c.s, {"did", c.did.id}, %{type: "extension", id: c.ext.id}, @actor)

    assert %{destination_type: "extension"} = Core.get_did!(c.s, c.did.id)

    assert :ok = CallFlow.assign(c.s, {"tc_closed", c.tc.id}, %{type: "hangup", id: nil}, @actor)
    assert %{closed_type: "hangup"} = Core.get_time_condition!(c.s, c.tc.id)

    assert :ok =
             CallFlow.assign(
               c.s,
               {"ivr_add", c.ivr.id},
               %{type: "extension", id: c.ext.id},
               @actor
             )

    assert ["1", "9", "2"] = Enum.map(Core.get_ivr!(c.s, c.ivr.id).options, & &1.key)

    assert :ok = CallFlow.assign(c.s, {"ivr_key", c.ivr.id, "9"}, %{type: nil, id: nil}, @actor)
    assert ["1", "2"] = Enum.map(Core.get_ivr!(c.s, c.ivr.id).options, & &1.key)

    assert :ok =
             CallFlow.assign(
               c.s,
               {"rg_no_answer", c.rg.id},
               %{type: "voicemail", id: c.ext.id},
               @actor
             )

    assert %{no_answer_type: "voicemail"} = Core.get_ring_group!(c.s, c.rg.id)

    # A queue: its agents and its overflow branch.
    {:ok, q} =
      Core.create_queue(c.s, %{name: "Support", members: [%{extension_id: c.ext.id}]}, @actor)

    assert :ok =
             CallFlow.assign(
               c.s,
               {"q_overflow", q.id},
               %{type: "ring_group", id: c.rg.id},
               @actor
             )

    assert %{overflow_type: "ring_group"} = Core.get_queue!(c.s, q.id)

    :ok = CallFlow.assign(c.s, {"did", c.did.id}, %{type: "queue", id: q.id}, @actor)
    tree = CallFlow.tree(Core.get_did!(c.s, c.did.id), CallFlow.data(c.s))

    assert [%{node: %{kind: "queue", members: [_], slots: [%{node: %{kind: "ring_group"}}]}}] =
             tree.slots

    # An announcement: its one branch, after it.
    {:ok, a} =
      Core.create_announcement(c.s, %{name: "Moved", prompt_id: Ecto.UUID.generate()}, @actor)

    :ok = CallFlow.assign(c.s, {"did", c.did.id}, %{type: "announcement", id: a.id}, @actor)
    assert :ok = CallFlow.assign(c.s, {"an_next", a.id}, %{type: "queue", id: q.id}, @actor)
    assert %{next_type: "queue"} = Core.get_announcement!(c.s, a.id)
    tree = CallFlow.tree(Core.get_did!(c.s, c.did.id), CallFlow.data(c.s))

    assert [
             %{
               node: %{
                 kind: "announcement",
                 slots: [%{ref: {"an_next", _}, node: %{kind: "queue"}}]
               }
             }
           ] =
             tree.slots

    # An AI voice agent: its one branch, when it does not answer.
    {:ok, v} =
      Core.create_voice_agent(c.s, %{name: "N", sip_user: "a", host: "a.example.com"}, @actor)

    :ok = CallFlow.assign(c.s, {"did", c.did.id}, %{type: "voice_agent", id: v.id}, @actor)
    assert :ok = CallFlow.assign(c.s, {"va_fallback", v.id}, %{type: "queue", id: q.id}, @actor)
    tree = CallFlow.tree(Core.get_did!(c.s, c.did.id), CallFlow.data(c.s))

    assert [%{node: %{kind: "voice_agent", slots: [%{node: %{kind: "queue"}}]}}] = tree.slots

    # Refused like the forms: another tenant's record.
    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    {:ok, foreign} = Core.create_extension(other, %{number: "101", name: "X"}, @actor)

    assert {:error, msg} =
             CallFlow.assign(c.s, {"did", c.did.id}, %{type: "extension", id: foreign.id}, @actor)

    assert msg =~ "organization"
  end
end
