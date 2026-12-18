defmodule QPBX.Core.Dialable do
  @moduledoc """
  Short numbers a phone can dial inside a tenant: extensions, ring groups, conference rooms, queues,
  paging groups, the phonebook's speed dials and call parking's numbers share one space, so a
  number belongs to one of them only.
  """
  import Ecto.Query
  alias QPBX.Core.{CallSettings, Conference, Contact, Extension, PagingGroup, Parking, ParkingLot}
  alias QPBX.Core.{Queue, RingGroup}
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
  refused too: a phone dialling it reaches the emergency service, never the number inside; so is
  one starting with the company's outside-line prefix (#87): a phone dialling it would go out.
  """
  def free(cs, tid, field, kind) do
    case Ecto.Changeset.get_field(cs, field) do
      nil ->
        cs

      number ->
        cond do
          number in QPBX.Core.Numbering.emergency_numbers(tid) ->
            Ecto.Changeset.add_error(cs, field, "is an emergency number")

          (prefix = outside_prefix(tid)) && String.starts_with?(number, prefix) ->
            Ecto.Changeset.add_error(cs, field, "starts with the outside-line prefix %{prefix}",
              prefix: prefix
            )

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

  @doc "The tenant's outside-line prefix (#87), or nil."
  @spec outside_prefix(binary()) :: String.t() | nil
  def outside_prefix(tid), do: CallSettings.of(tid).outside_prefix

  @doc "The tenant's short numbers (any kind, and call parking's) that start with `prefix`."
  @spec starting_with(binary(), String.t()) :: [String.t()]
  def starting_with(tid, prefix) do
    like = prefix <> "%"

    kinds =
      Enum.flat_map(@kinds, fn {_, {schema, f}} ->
        Repo.all(
          from r in schema,
            where: r.tenant_id == ^tid and like(field(r, ^f), ^like),
            select: field(r, ^f)
        )
      end)

    lot = Parking.of(tid)
    parked = if lot.enabled, do: ParkingLot.numbers(lot), else: []
    Enum.sort(Enum.uniq(kinds ++ Enum.filter(parked, &String.starts_with?(&1, prefix))))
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
    lot = Parking.of(tid)
    lot.enabled and number in ParkingLot.numbers(lot)
  end
end
