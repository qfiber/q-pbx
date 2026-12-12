defmodule QPBX.Core.QueuesTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core

  setup do
    tenant = tenant_fixture()
    scope = Core.scope_for(user_fixture(tenant, "tenant_admin"))
    actor = {:system, "test"}
    {:ok, e101} = Core.create_extension(scope, %{number: "101", name: "Dana"}, actor)
    {:ok, e102} = Core.create_extension(scope, %{number: "102", name: "Lior"}, actor)
    %{tenant: tenant, scope: scope, actor: actor, e101: e101, e102: e102}
  end

  test "a queue with its agents in order, an overflow destination, audited; changed and deleted",
       %{scope: scope, actor: actor, e101: e101, e102: e102} do
    {:ok, q} =
      Core.create_queue(
        scope,
        %{
          name: "Support",
          number: "600",
          strategy: "round_robin",
          members: [%{extension_id: e102.id}, %{extension_id: e101.id}],
          overflow_type: "voicemail",
          overflow_id: e101.id,
          hold_prompt_id: music = Ecto.UUID.generate()
        },
        actor
      )

    assert q.hold_prompt_id == music

    assert Enum.map(q.members, & &1.extension_id) == [e102.id, e101.id]
    assert {q.ring_seconds, q.max_wait_seconds, q.wrapup_seconds} == {15, 300, 10}
    assert [%{name: "Support"}] = Core.list_queues(scope)

    {:ok, q} = Core.update_queue(scope, q, %{max_wait_seconds: nil, members: []}, actor)
    assert q.members == [] and is_nil(q.max_wait_seconds)

    assert is_nil(q.announce_seconds)
    assert {:error, cs} = Core.update_queue(scope, q, %{announce_seconds: 5}, actor)
    assert %{announce_seconds: [_]} = errors_on(cs)
    {:ok, _} = Core.delete_queue(scope, q, actor)
    assert Core.list_queues(scope) == []

    actions =
      Repo.all(from a in Core.AuditLog, where: like(a.action, "queue.%"), select: a.action)

    assert Enum.sort(actions) == ~w(queue.create queue.delete queue.update)
  end

  test "rules: a strategy it does not have, an agent twice or another company's, a number taken",
       %{scope: scope, actor: actor, e101: e101} do
    assert {:error, cs} = Core.create_queue(scope, %{name: "A", strategy: "random"}, actor)
    assert errors_on(cs).strategy

    assert {:error, cs} =
             Core.create_queue(
               scope,
               %{name: "A", members: [%{extension_id: e101.id}, %{extension_id: e101.id}]},
               actor
             )

    assert "has an agent twice" in errors_on(cs).members

    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))

    {:ok, theirs} =
      Core.create_extension(other, %{number: "101", name: "Theirs"}, {:system, "test"})

    assert {:error, cs} =
             Core.create_queue(scope, %{name: "A", members: [%{extension_id: theirs.id}]}, actor)

    assert errors_on(cs).members

    # Extensions, ring groups, rooms and queues share one number space.
    assert {:error, cs} = Core.create_queue(scope, %{name: "A", number: "101"}, actor)
    assert errors_on(cs).number
    {:ok, _} = Core.create_queue(scope, %{name: "B", number: "600"}, actor)
    assert {:error, cs} = Core.create_extension(scope, %{number: "600", name: "X"}, actor)
    assert errors_on(cs).number
  end

  test "the plan's most queues; a queue as a destination, the company's own only", %{
    tenant: tenant,
    scope: scope,
    actor: actor
  } do
    {:ok, _} = Core.update_tenant(tenant, %{limit_overrides: %{"max_queues" => 1}}, actor)
    {:ok, q} = Core.create_queue(scope, %{name: "Sales"}, actor)
    assert {:error, cs} = Core.create_queue(scope, %{name: "Support"}, actor)
    assert "the plan allows 1 queues" in errors_on(cs).name

    # Wherever calls are sent: here, a ring group's no-answer step.
    assert {:ok, %{no_answer_type: "queue"}} =
             Core.create_ring_group(
               scope,
               %{name: "Front", no_answer_type: "queue", no_answer_id: q.id},
               actor
             )

    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))

    assert {:error, _} =
             Core.create_ring_group(
               other,
               %{name: "Front", no_answer_type: "queue", no_answer_id: q.id},
               actor
             )
  end
end
