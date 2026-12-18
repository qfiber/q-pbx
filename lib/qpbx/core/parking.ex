defmodule QPBX.Core.Parking do
  @moduledoc """
  A tenant's parking settings (`QPBX.Core.ParkingLot`). Its numbers share the short-number
  space with extensions and ring groups (`QPBX.Core.Dialable`). Changes announce
  `ConfigChanged` (kind `parking`).
  """
  alias QPBX.Core.{Changes, Dialable, ParkingLot, Scope}
  alias QPBX.Repo

  @doc "The tenant's lot: its own, else the defaults."
  def get(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do: Scope.run(scope, fn -> of(tid) end)

  @doc false
  # For call control's snapshot and Dialable, inside the tenant's scope.
  def of(tid), do: Repo.get_by(ParkingLot, tenant_id: tid) || %ParkingLot{tenant_id: tid}

  def change(%ParkingLot{} = lot, attrs \\ %{}), do: ParkingLot.changeset(lot, attrs)

  def save(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    Scope.run(scope, fn ->
      lot = of(tid)
      cs = lot |> ParkingLot.changeset(attrs) |> free_numbers(tid)
      op = if lot.id, do: &Changes.update/3, else: &Changes.insert/3
      op.(cs, actor, "parking.update")
    end)
    |> Changes.announce(tid, "parking")
  end

  # The lot's numbers must not be an extension's, a ring group's or a conference room's.
  defp free_numbers(%{valid?: false} = cs, _tid), do: cs

  defp free_numbers(cs, tid) do
    numbers = ParkingLot.numbers(Ecto.Changeset.apply_changes(cs))

    taken = Dialable.used(tid, numbers)
    prefix = Dialable.outside_prefix(tid)

    cond do
      taken != [] ->
        Ecto.Changeset.add_error(cs, :first_slot, "uses numbers already taken: %{numbers}",
          numbers: Enum.join(taken, ", ")
        )

      # A phone dialling them would go out (#87).
      prefix && Enum.any?(numbers, &String.starts_with?(&1, prefix)) ->
        Ecto.Changeset.add_error(cs, :number, "starts with the outside-line prefix %{prefix}",
          prefix: prefix
        )

      true ->
        cs
    end
  end
end
