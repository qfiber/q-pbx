defmodule QPBX.Core.ConferencesTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.{AuditLog, Pin}

  setup do
    tenant = tenant_fixture()

    %{
      tenant: tenant,
      scope: Core.scope_for(user_fixture(tenant, "tenant_admin")),
      actor: {:system, "test"}
    }
  end

  test "PINs are stored hashed, never in the audit log; a PIN left out stays; one removed goes",
       %{scope: scope, actor: actor} do
    {:ok, room} =
      Core.create_conference(
        scope,
        %{name: "Board", number: "700", pin: "4826", moderator_pin: "9371"},
        actor
      )

    assert Pin.ok?(room.pin_hash, "4826")
    assert Pin.ok?(room.moderator_pin_hash, "9371")
    refute inspect(Repo.all(AuditLog)) =~ ~s("4826")

    {:ok, room} = Core.update_conference(scope, room, %{name: "Board room"}, actor)
    assert room.pin_hash

    {:ok, room} = Core.update_conference(scope, room, %{remove_pin: true}, actor)
    assert is_nil(room.pin_hash) and room.moderator_pin_hash
  end

  test "rules: weak or equal PINs, waiting without a moderator PIN, a number another kind has",
       %{scope: scope, actor: actor} do
    assert {:error, cs} = Core.create_conference(scope, %{name: "A", pin: "1234"}, actor)
    assert "too easy to guess" in errors_on(cs).pin

    assert {:error, cs} =
             Core.create_conference(
               scope,
               %{name: "A", pin: "4826", moderator_pin: "4826"},
               actor
             )

    assert errors_on(cs).moderator_pin != []

    assert {:error, cs} =
             Core.create_conference(scope, %{name: "A", wait_for_moderator: true}, actor)

    assert "needs a moderator PIN" in errors_on(cs).wait_for_moderator

    {:ok, _} = Core.create_extension(scope, %{number: "701", name: "Ext"}, actor)
    assert {:error, cs} = Core.create_conference(scope, %{name: "A", number: "701"}, actor)
    assert "is already in use" in errors_on(cs).number
  end

  test "the plan's room limit; a number can point at a room", %{
    tenant: tenant,
    scope: scope,
    actor: actor
  } do
    {:ok, _} = Core.update_tenant(tenant, %{limit_overrides: %{"max_conferences" => 1}}, actor)
    {:ok, room} = Core.create_conference(scope, %{name: "One"}, actor)
    assert {:error, cs} = Core.create_conference(scope, %{name: "Two"}, actor)
    assert errors_on(cs).name != []

    cs =
      %QPBX.Core.Did{tenant_id: tenant.id}
      |> Ecto.Changeset.change(%{destination_type: "conference", destination_id: room.id})
      |> QPBX.Core.Destination.validate(tenant.id)

    assert cs.valid?
  end
end
