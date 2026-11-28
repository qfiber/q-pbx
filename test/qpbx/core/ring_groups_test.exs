defmodule QPBX.Core.RingGroupsTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  setup do
    t = tenant_fixture()
    s = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, e101} = Core.create_extension(s, %{number: "101", name: "A"}, @actor)
    {:ok, e102} = Core.create_extension(s, %{number: "102", name: "B"}, @actor)
    %{s: s, e101: e101, e102: e102}
  end

  defp members(list),
    do:
      for(
        {m, i} <- Enum.with_index(list),
        into: %{},
        do: {to_string(i), m}
      )

  test "a group with extensions and an outside number; where nobody answers goes", %{
    s: s,
    e101: e101,
    e102: e102
  } do
    assert {:ok, g} =
             Core.create_ring_group(
               s,
               %{
                 name: "Sales",
                 number: "600",
                 strategy: "sequential",
                 members:
                   members([
                     %{type: "extension", extension_id: e102.id},
                     %{type: "extension", extension_id: e101.id},
                     %{type: "external", number: "+972501234567"}
                   ]),
                 no_answer_type: "voicemail",
                 no_answer_id: e101.id
               },
               @actor
             )

    assert [%{extension_id: id102}, %{extension_id: _}, %{number: "+972501234567"}] = g.members
    assert id102 == e102.id
    assert [%{name: "Sales"}] = Core.list_ring_groups(s)

    assert {:error, cs} =
             Core.update_ring_group(
               s,
               g,
               %{members: members([%{type: "external", number: "0501"}])},
               @actor
             )

    assert %{members: [%{number: [_ | _]}]} = errors_on(cs)

    # A list given replaces the members, in its order.
    {:ok, g} =
      Core.update_ring_group(
        s,
        g,
        %{members: members([%{type: "extension", extension_id: e101.id}])},
        @actor
      )

    assert [%{extension_id: id}] = g.members
    assert id == e101.id
  end

  test "members and the no-answer destination must be the tenant's", %{s: s} do
    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    {:ok, foreign} = Core.create_extension(other, %{number: "101", name: "X"}, @actor)

    assert {:error, cs} =
             Core.create_ring_group(
               s,
               %{name: "G", members: members([%{type: "extension", extension_id: foreign.id}])},
               @actor
             )

    assert errors_on(cs)[:members]

    assert {:error, cs} =
             Core.create_ring_group(
               s,
               %{name: "G", no_answer_type: "voicemail", no_answer_id: foreign.id},
               @actor
             )

    assert errors_on(cs)[:no_answer_id]
  end

  test "extensions and ring groups share the short numbers", %{s: s} do
    assert {:error, cs} = Core.create_ring_group(s, %{name: "G", number: "101"}, @actor)
    assert "is already in use" in errors_on(cs).number
    {:ok, _} = Core.create_ring_group(s, %{name: "G", number: "600"}, @actor)
    assert {:error, cs} = Core.create_extension(s, %{number: "600", name: "C"}, @actor)
    assert "is already in use" in errors_on(cs).number
    assert {:error, cs} = Core.create_ring_group(s, %{name: "H", number: "600"}, @actor)
    assert errors_on(cs)[:number]
  end

  test "a number can point at a ring group of the tenant only", %{s: s} do
    {:ok, g} = Core.create_ring_group(s, %{name: "G"}, @actor)
    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.50"}]},
        @actor
      )

    tid = Core.my_tenant(s).id

    {:ok, did} =
      Core.create_did(p, %{number: "+97221239999", trunk_id: trunk.id, tenant_id: tid}, @actor)

    assert {:ok, %{destination_type: "ring_group"}} =
             Core.set_did_destination(
               s,
               Core.get_did!(s, did.id),
               %{destination_type: "ring_group", destination_id: g.id},
               @actor
             )

    assert {:ok, _} = Core.delete_ring_group(s, g, @actor)
  end
end
