defmodule QPBX.Core.IvrsTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  setup do
    t = tenant_fixture()
    s = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "A"}, @actor)
    %{t: t, s: s, ext: ext}
  end

  test "a menu with options and a nested menu; keys once each; one greeting", %{s: s, ext: ext} do
    {:ok, sub} = Core.create_ivr(s, %{name: "Sales menu"}, @actor)

    assert {:ok, main} =
             Core.create_ivr(
               s,
               %{
                 "name" => "Main",
                 "system_prompt" => "ivr/ivr-thank_you_for_calling.wav",
                 "direct_dial" => "true",
                 "options" => %{
                   "0" => %{"key" => "1", "type" => "extension", "id" => ext.id},
                   "1" => %{"key" => "2", "type" => "ivr", "id" => sub.id},
                   "2" => %{"key" => "9", "type" => "external", "number" => "+972501234567"}
                 },
                 "timeout_type" => "voicemail",
                 "timeout_id" => ext.id
               },
               @actor
             )

    assert [%{key: "1"}, %{key: "2", type: "ivr"}, %{key: "9", number: "+972501234567"}] =
             main.options

    assert {:error, cs} =
             Core.update_ivr(
               s,
               main,
               %{
                 "options" => %{
                   "0" => %{"key" => "1", "type" => "hangup"},
                   "1" => %{"key" => "1", "type" => "hangup"}
                 }
               },
               @actor
             )

    assert "each key can be used once" in errors_on(cs).options

    assert {:error, cs} =
             Core.update_ivr(s, main, %{"prompt_id" => Ecto.UUID.generate()}, @actor)

    assert errors_on(cs)[:prompt_id]

    assert {:error, cs} =
             Core.update_ivr(
               s,
               main,
               %{"options" => %{"0" => %{"key" => "x", "type" => "hangup"}}},
               @actor
             )

    assert %{options: [%{key: [_]}]} = errors_on(cs)
    assert {:ok, _} = Core.delete_ivr(s, main, @actor)
  end

  test "options point only at the tenant's records", %{s: s} do
    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    {:ok, foreign} = Core.create_ivr(other, %{name: "Theirs"}, @actor)

    assert {:error, cs} =
             Core.create_ivr(
               s,
               %{name: "Main", options: [%{key: "1", type: "ivr", id: foreign.id}]},
               @actor
             )

    assert %{options: [%{id: [_]}]} = errors_on(cs)
  end

  test "as many menus as the plan allows", %{t: t, s: s} do
    QPBX.Repo.update!(Ecto.Changeset.change(t, limit_overrides: %{"max_ivrs" => 1}))
    {:ok, _} = Core.create_ivr(s, %{name: "One"}, @actor)
    assert {:error, cs} = Core.create_ivr(s, %{name: "Two"}, @actor)
    assert "the plan allows 1 IVRs" in errors_on(cs).name
  end
end
