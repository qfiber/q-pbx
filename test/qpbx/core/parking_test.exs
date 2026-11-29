defmodule QPBX.Core.ParkingTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  setup do
    %{s: Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))}
  end

  test "the defaults until saved; saved settings; slots as dialled", %{s: s} do
    assert %{id: nil, number: "70", first_slot: 71, slots: 8, timeout_seconds: 45} =
             lot = Core.parking(s)

    assert Core.parking_slots(lot) == ~w(71 72 73 74 75 76 77 78)

    assert {:ok, %{number: "800", first_slot: 801, slots: 3}} =
             Core.save_parking(s, %{number: "800", first_slot: 801, slots: 3}, @actor)

    assert {:ok, %{timeout_seconds: 60}} = Core.save_parking(s, %{timeout_seconds: 60}, @actor)
    assert %{number: "800", timeout_seconds: 60} = Core.parking(s)
  end

  test "parking numbers and extension or ring group numbers never overlap", %{s: s} do
    assert {:error, cs} = Core.create_extension(s, %{number: "72", name: "X"}, @actor)
    assert "is already in use" in errors_on(cs).number
    assert {:error, _} = Core.create_ring_group(s, %{name: "G", number: "70"}, @actor)

    {:ok, _} = Core.create_extension(s, %{number: "601", name: "Y"}, @actor)
    assert {:error, cs} = Core.save_parking(s, %{first_slot: 600, slots: 5}, @actor)
    assert errors_on(cs).first_slot |> hd() =~ "601"

    assert {:error, cs} = Core.save_parking(s, %{number: "72"}, @actor)
    assert "is one of the slots" in errors_on(cs).number

    # Off, its numbers are free for extensions.
    {:ok, _} = Core.save_parking(s, %{enabled: false}, @actor)
    assert {:ok, _} = Core.create_extension(s, %{number: "72", name: "Z"}, @actor)
  end
end
