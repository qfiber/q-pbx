defmodule QPBX.Telephony.Parked do
  @moduledoc """
  Parked calls (`QPBX.Core.ParkingLot`): one registry key per occupied slot, `{tenant_id,
  slot}`, held by the parked call's own process, so a slot frees itself when that call ends.
  The value says who is parked and who parked it, for the portal.
  """
  @registry QPBX.Telephony.ParkSlots

  @doc """
  Takes `slot` (or, when nil, the first free one of `slots`) for the calling process.
  `{:ok, slot}` or `:full` (or `:taken`, a given slot in use).
  """
  def claim(tid, nil, slots, info),
    do:
      Enum.find_value(slots, :full, &(match?({:ok, _}, claim(tid, &1, slots, info)) && {:ok, &1}))

  def claim(tid, slot, _slots, info) do
    case Registry.register(@registry, {tid, slot}, info) do
      {:ok, _} -> {:ok, slot}
      {:error, {:already_registered, _}} -> :taken
    end
  end

  def release(tid, slot), do: Registry.unregister(@registry, {tid, slot})

  @doc "The call process parked in a slot, or nil."
  def holder(tid, slot) do
    case Registry.lookup(@registry, {tid, slot}) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  @doc "A tenant's parked calls: `[%{slot, caller, parker, since}]`, by slot."
  def list(tid) do
    @registry
    |> Registry.select([{{{:"$1", :"$2"}, :_, :"$3"}, [{:==, :"$1", tid}], [{{:"$2", :"$3"}}]}])
    |> Enum.map(fn {slot, info} -> Map.put(info, :slot, slot) end)
    |> Enum.sort_by(&String.to_integer(&1.slot))
  end
end
