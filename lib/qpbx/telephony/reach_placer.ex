defmodule QPBX.Telephony.ReachPlacer do
  @moduledoc """
  Hands Reach's waiting calls (`QPBX.Reach`, #44) to `ReachDial`, once per cell
  (`Telephony.control_children/0`): every second, each company's calls that are due, as many as
  its pacing, its plan's free lines and the cell's own cap let through. The calls wait in the
  database, so a restart or another leader goes on where this one stopped.
  """
  use GenServer
  require Logger
  alias QPBX.Reach
  alias QPBX.Telephony.{Admission, Cache, ReachDial, UsageAlerts}

  @every 1000
  # shortcut: at most this many Reach calls ringing at once in a cell, shared by its companies;
  # make it a platform setting when one cell's carriers take more.
  @dialling 100

  @doc "The most calls dialled at once (the `reach` queue's size)."
  def dialling, do: @dialling

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    Process.send_after(self(), :tick, @every)
    {:ok, nil}
  end

  @impl true
  def handle_info(:tick, s) do
    tick(DateTime.utc_now())
    Process.send_after(self(), :tick, @every)
    {:noreply, s}
  end

  @doc false
  def tick(now) do
    # Another order each time, so no company is always served first.
    now |> Reach.due_tenants() |> Enum.shuffle() |> place_all(now)
  rescue
    e -> Logger.error("Reach calls: #{Exception.message(e)}")
  end

  defp place_all([], _now), do: :ok

  defp place_all(tenants, now) do
    room = @dialling - Reach.dialling()
    share = max(div(room, length(tenants)), 1)
    _left = Enum.reduce(tenants, room, &(&2 - place(&1, min(share, &2), now)))
    :ok
  end

  # One company's trouble is not the others'.
  defp place(tid, room, now) do
    %{tenant: tenant, limits: limits} = snapshot = Cache.tenant(tid)
    calls = Reach.take(tenant, limits, min(room, free_lines(tid, limits)), now)
    for call <- calls, do: %{reach_id: call.id} |> ReachDial.new() |> Oban.insert!()
    usage(snapshot, Enum.count(calls, &(&1.tried_at == [])), now)
    length(calls)
  rescue
    e ->
      Logger.error("Reach calls of #{tid}: #{Exception.message(e)}")
      0
  end

  defp free_lines(tid, limits) do
    for {limit, key} <- [max_concurrent_calls_total: :total, max_concurrent_calls_outbound: :out],
        cap = limits[limit],
        reduce: @dialling do
      free -> min(free, cap - Admission.count({key, tid}))
    end
  end

  defp usage(_snapshot, 0, _now), do: :ok

  defp usage(%{tenant: tenant} = snapshot, new, now),
    do: UsageAlerts.after_reach(snapshot, new, Reach.month(tenant, now), now)
end
