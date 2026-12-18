defmodule QPBX.Core.Dialable do
  @moduledoc """
  Short numbers a phone can dial inside a tenant: extensions, ring groups, conference rooms, queues,
  paging groups, the phonebook's speed dials and call parking's numbers share one space, so a
  number belongs to one of them only.
  """
  import Ecto.Query
  alias QPBX.Core.{Conference, Contact, Extension, PagingGroup, Queue, RingGroup}
  alias QPBX.Repo

  # Each kind's table and the field its number is in.
  @kinds [
    extension: {Extension, :number},
    ring_group: {RingGroup, :number},
    conference: {Conference, :number},
    queue: {Queue, :number},
    paging_group: {PagingGroup, :number},
    contact: {Contact, :speed_dial}
  ]

  @doc """
  Adds an error to `field` when its number belongs to another kind in the tenant (`kind`:
  `:extension`, `:ring_group`, `:conference`, `:queue`, `:paging_group` or `:contact`) or to call parking. Two of the same kind are
  kept apart by their table's unique index. An emergency number of the tenant's country is
  refused too: a phone dialling it reaches the emergency service, never the number inside.
  """
  def free(cs, tid, field, kind) do
    case Ecto.Changeset.get_field(cs, field) do
      nil ->
        cs

      number ->
        cond do
          number in QPBX.Core.Numbering.emergency_numbers(tid) ->
            Ecto.Changeset.add_error(cs, field, "is an emergency number")

          taken?(kind, tid, number) ->
            Ecto.Changeset.add_error(cs, field, "is already in use")

          true ->
            cs
        end
    end
  end

  @doc "Which of `numbers` an extension, ring group, conference room, queue, paging group or speed dial of the tenant has."
  @spec used(binary(), [String.t()]) :: [String.t()]
  def used(tid, numbers) do
    Enum.flat_map(@kinds, fn {_, {schema, f}} ->
      Repo.all(
        from r in schema,
          where: r.tenant_id == ^tid and field(r, ^f) in ^numbers,
          select: field(r, ^f)
      )
    end)
  end

  defp taken?(kind, tid, number) do
    parking?(tid, number) or
      Enum.any?(@kinds, fn {other, {schema, f}} ->
        other != kind and
          Repo.exists?(from r in schema, where: r.tenant_id == ^tid and field(r, ^f) == ^number)
      end)
  end

  # Call parking's number and slots (`QPBX.Core.Parking`), while parking is on.
  defp parking?(tid, number) do
    lot = QPBX.Core.Parking.of(tid)
    lot.enabled and number in QPBX.Core.ParkingLot.numbers(lot)
  end
end
