defmodule QPBX.Core.Dialable do
  @moduledoc """
  Short numbers a phone can dial inside a tenant: extensions, ring groups and call parking's
  numbers share one space, so a number belongs to one of them only.
  """
  import Ecto.Query
  alias QPBX.Core.{Extension, RingGroup}
  alias QPBX.Repo

  @doc """
  Adds an error to `field` when its number belongs to the other kind in the tenant: for an
  extension (`kind: :extension`), a ring group; for a ring group, an extension. (Two of the
  same kind are kept apart by their table's unique index.)
  """
  def free(cs, tid, field, kind) do
    case Ecto.Changeset.get_field(cs, field) do
      nil ->
        cs

      number ->
        if taken?(kind, tid, number),
          do: Ecto.Changeset.add_error(cs, field, "is already in use"),
          else: cs
    end
  end

  defp taken?(:extension, tid, number),
    do:
      parking?(tid, number) or
        Repo.exists?(from g in RingGroup, where: g.tenant_id == ^tid and g.number == ^number)

  defp taken?(:ring_group, tid, number),
    do:
      parking?(tid, number) or
        Repo.exists?(from e in Extension, where: e.tenant_id == ^tid and e.number == ^number)

  # Call parking's number and slots (`QPBX.Core.Parking`), while parking is on.
  defp parking?(tid, number) do
    lot = QPBX.Core.Parking.of(tid)
    lot.enabled and number in QPBX.Core.ParkingLot.numbers(lot)
  end
end
