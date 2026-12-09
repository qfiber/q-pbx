defmodule QPBX.Core.Dialable do
  @moduledoc """
  Short numbers a phone can dial inside a tenant: extensions, ring groups, conference rooms, queues,
  paging groups and call parking's numbers share one space, so a number belongs to one of them only.
  """
  import Ecto.Query
  alias QPBX.Core.{Conference, Extension, PagingGroup, Queue, RingGroup}
  alias QPBX.Repo

  @kinds [
    extension: Extension,
    ring_group: RingGroup,
    conference: Conference,
    queue: Queue,
    paging_group: PagingGroup
  ]

  @doc """
  Adds an error to `field` when its number belongs to another kind in the tenant (`kind`:
  `:extension`, `:ring_group`, `:conference`, `:queue` or `:paging_group`) or to call parking. Two of the same kind are
  kept apart by their table's unique index.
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

  @doc "Which of `numbers` an extension, ring group, conference room, queue or paging group of the tenant has."
  @spec used(binary(), [String.t()]) :: [String.t()]
  def used(tid, numbers) do
    Enum.flat_map(@kinds, fn {_, schema} ->
      Repo.all(
        from r in schema, where: r.tenant_id == ^tid and r.number in ^numbers, select: r.number
      )
    end)
  end

  defp taken?(kind, tid, number) do
    parking?(tid, number) or
      Enum.any?(@kinds, fn {other, schema} ->
        other != kind and
          Repo.exists?(from r in schema, where: r.tenant_id == ^tid and r.number == ^number)
      end)
  end

  # Call parking's number and slots (`QPBX.Core.Parking`), while parking is on.
  defp parking?(tid, number) do
    lot = QPBX.Core.Parking.of(tid)
    lot.enabled and number in QPBX.Core.ParkingLot.numbers(lot)
  end
end
