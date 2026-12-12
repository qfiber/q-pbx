defmodule QPBX.Core.AnnouncementsTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  setup do
    s = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "A"}, @actor)
    %{s: s, ext: ext}
  end

  test "a recording and where the call goes after it; changed, audited, removed", %{
    s: s,
    ext: ext
  } do
    prompt = Ecto.UUID.generate()

    assert {:ok, a} =
             Core.create_announcement(
               s,
               %{
                 "name" => "Moved",
                 "prompt_id" => prompt,
                 "next_type" => "voicemail",
                 "next_id" => ext.id,
                 "next_number" => "+972501234567"
               },
               @actor
             )

    # A kind that points at a record keeps no number.
    assert %{prompt_id: ^prompt, next_type: "voicemail", next_number: nil, skippable: false} = a

    assert {:ok, a} =
             Core.update_announcement(s, a, %{"skippable" => "true", "next_type" => ""}, @actor)

    assert %{skippable: true, next_type: nil, next_id: nil} = a
    assert [%{name: "Moved"}] = Core.list_announcements(s)
    assert {:ok, _} = Core.delete_announcement(s, a, @actor)
    assert [] = Core.list_announcements(s)

    actions = for e <- Core.list_audit_logs(tenant_id: s.tenant_id), do: e.action
    assert "announcement.create" in actions and "announcement.delete" in actions
  end

  test "a name and a recording are needed; names once per company", %{s: s} do
    assert {:error, cs} = Core.create_announcement(s, %{}, @actor)
    assert %{name: [_], prompt_id: [_]} = errors_on(cs)

    attrs = %{name: "Closed", prompt_id: Ecto.UUID.generate()}
    assert {:ok, _} = Core.create_announcement(s, attrs, @actor)
    assert {:error, cs} = Core.create_announcement(s, attrs, @actor)
    assert errors_on(cs)[:name]
  end

  test "it sends calls only to the company's own records", %{s: s} do
    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    {:ok, foreign} = Core.create_ivr(other, %{name: "Theirs"}, @actor)

    assert {:error, cs} =
             Core.create_announcement(
               s,
               %{
                 name: "A",
                 prompt_id: Ecto.UUID.generate(),
                 next_type: "ivr",
                 next_id: foreign.id
               },
               @actor
             )

    assert errors_on(cs)[:next_id]
  end

  test "a number can point at it", %{s: s} do
    {:ok, a} = Core.create_announcement(s, %{name: "A", prompt_id: Ecto.UUID.generate()}, @actor)
    assert "announcement" in Core.Did.destination_types()
    assert Core.Destination.by_id?("announcement")
    refute Core.Destination.by_id?("hangup")
    assert a.id
  end
end
