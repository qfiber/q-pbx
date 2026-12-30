defmodule QPBX.Telephony.Admission do
  @moduledoc """
  Call admission (toll-fraud protection), run by the call process:

    * a suspended company (`QPBX.Core.Suspension`) makes and gets no call but emergency ones;
    * `admit_call/4` when a call starts: the tenant's total and inbound concurrent caps, its
      reseller's over all its companies (in a cell of a directory the cell's share of it, the refusal's
      detail then `cell_share`), and the calling extension's own cap; emergency calls pass them all;
    * `admit_outbound/3` before every bridge to a carrier: emergency numbers pass (logged);
      otherwise the destination class must be allowed by the plan (none
      ticked, none allowed), no fraud block for a risky class, the outbound concurrent cap, the
      class's minutes per hour, day and month and the total outbound minutes per day and
      month; risky attempts feed the velocity rules (`Fraud`).

  A refusal is audited and announced (`LimitReached`). Concurrency is counted from live call
  processes (`QPBX.Telephony.Active`); a process leaving frees its slots.
  """
  require Logger
  alias QPBX.Core.Plan
  alias QPBX.Events
  alias QPBX.Events.LimitReached
  alias QPBX.Telephony.{Cache, Fraud, Usage}

  @active QPBX.Telephony.Active
  @actor {:system, "admission"}

  ## Concurrency

  def join(key), do: Registry.register(@active, key, nil)
  def leave(key), do: Registry.unregister(@active, key)
  def count(key), do: length(Registry.lookup(@active, key))

  @doc """
  A call starts: `direction` is :inbound (from a carrier) or :internal (from a phone).
  `emergency?`: the call is to an emergency number, which neither a cap nor a suspension stops.
  """
  def admit_call(snapshot, direction, ext_id, emergency? \\ false)

  def admit_call(%{suspended: true, tenant: %{id: tid}}, direction, _ext_id, false) do
    Logger.info("admission: #{tid} is suspended, #{direction} call refused")
    {:reject, if(direction == :inbound, do: "UNALLOCATED_NUMBER", else: "OUTGOING_CALL_BARRED")}
  end

  def admit_call(%{tenant: %{id: tid}} = snapshot, direction, ext_id, true),
    do: enter(tid, snapshot[:reseller], direction, ext_id)

  def admit_call(%{tenant: %{id: tid}, limits: limits} = snapshot, direction, ext_id, false) do
    reseller = snapshot[:reseller]

    cond do
      reseller && over?(calls_cap(reseller), {:reseller, reseller.id}) ->
        Cache.reseller_refused(reseller.id)

        refuse(
          tid,
          :reseller_max_concurrent_calls,
          "NORMAL_CIRCUIT_CONGESTION",
          share_detail(reseller)
        )

      over?(limits[:max_concurrent_calls_total], {:total, tid}) ->
        refuse(tid, :max_concurrent_calls_total, "NORMAL_CIRCUIT_CONGESTION")

      direction == :inbound and over?(limits[:max_concurrent_calls_inbound], {:in, tid}) ->
        refuse(tid, :max_concurrent_calls_inbound, "NORMAL_CIRCUIT_CONGESTION")

      ext_id && over?(limits[:max_concurrent_calls_per_extension], {:ext, ext_id}) ->
        refuse(tid, :max_concurrent_calls_per_extension, "USER_BUSY")

      true ->
        enter(tid, reseller, direction, ext_id)
    end
  end

  @doc "The most calls at once a snapshot's `reseller` may have here: in a cell of a directory its share of the limit."
  def calls_cap(%{max_calls: nil}), do: nil
  # A share of nil (never told one) is more than any number.
  def calls_cap(%{max_calls: max} = reseller), do: min(Cache.call_share(reseller), max)

  defp share_detail(r), do: if(calls_cap(r) < r.max_calls, do: "cell_share")

  defp enter(tid, reseller, direction, ext_id) do
    join({:total, tid})
    if reseller, do: join({:reseller, reseller.id})
    if direction == :inbound, do: join({:in, tid})
    if ext_id, do: join({:ext, ext_id})
    :ok
  end

  @doc """
  Before a bridge to a carrier. `trunk_call`: `%{e164:, class:, emergency:}`. Returns
  `{:ok, seconds_left}` (nil: no minute cap applies) or `{:reject, cause}`.
  """
  def admit_outbound(snapshot, %{emergency: true, e164: number} = meta, from) do
    Logger.warning("emergency call to #{number} from #{inspect(from)}")
    QPBX.Core.audit(@actor, "call.emergency", nil, %{number: number, from: from})

    with %{number: shown, ext_id: ext_id} when is_binary(ext_id) <- meta[:callback],
         do: QPBX.Telephony.EmergencyCallbacks.note(snapshot.tenant.id, shown, ext_id)

    {:ok, nil}
  end

  def admit_outbound(%{suspended: true, tenant: t}, trunk_call, _from) do
    Logger.info("admission: #{t.id} is suspended, call to #{trunk_call.e164} refused")
    {:reject, "OUTGOING_CALL_BARRED"}
  end

  def admit_outbound(%{tenant: t, limits: limits}, %{class: class} = trunk_call, _from) do
    tid = t.id
    risky? = class in Cache.platform().risky_classes

    with :ok <- class_allowed(tid, class, t.plan),
         :ok <- not_blocked(tid, risky?),
         :ok <- cap(tid, limits, :max_concurrent_calls_outbound, {:out, tid}),
         {:ok, left} <- minutes(tid, t.timezone, class, limits),
         :ok <- velocity(tid, t.timezone, risky?) do
      join({:out, tid})
      {:ok, left}
    else
      {:reject, _} = reject ->
        Logger.info("admission: #{tid} refused to #{trunk_call.e164} (#{class})")
        reject
    end
  end

  defp class_allowed(tid, class, plan) do
    if class_allowed?(class, plan),
      do: :ok,
      else: refuse(tid, :destination_class, "OUTGOING_CALL_BARRED", class)
  end

  @doc "Whether the plan allows calls to a destination class (no side effects)."
  def class_allowed?(class, plan) do
    class in plan.allowed_destination_classes
  end

  defp not_blocked(tid, true),
    do: if(Fraud.blocked?(tid), do: refuse(tid, :fraud_block, "OUTGOING_CALL_BARRED"), else: :ok)

  defp not_blocked(_tid, false), do: :ok

  defp cap(tid, limits, limit, key),
    do:
      if(over?(limits[limit], key),
        do: refuse(tid, limit, "NORMAL_CIRCUIT_CONGESTION"),
        else: :ok
      )

  # Minute caps of the class (hour, day, month) and the totals (day, month); the call may last
  # as long as the tightest one has left.
  defp minutes(tid, timezone, class, limits) do
    used = Usage.used(tid, timezone)
    mine = Map.get(used, class, %{hour: 0, day: 0, month: 0})
    total = fn period -> used |> Map.values() |> Enum.map(&(&1[period] || 0)) |> Enum.sum() end

    checks =
      for(
        {p, key} <- [{"hour", :hour}, {"day", :day}, {"month", :month}],
        do: {Plan.class_minutes_limit(class, p), mine[key] || 0}
      ) ++
        [{:outbound_minutes_per_day, total.(:day)}, {:outbound_minutes_per_month, total.(:month)}]

    left =
      for {limit, used_s} <- checks,
          cap = limits[limit],
          is_integer(cap),
          do: {limit, cap * 60 - used_s}

    case Enum.find(left, fn {_l, s} -> s <= 0 end) do
      {limit, _} -> refuse(tid, limit, "OUTGOING_CALL_BARRED")
      nil -> {:ok, left |> Enum.map(&elem(&1, 1)) |> Enum.min(fn -> nil end)}
    end
  end

  defp velocity(_tid, _tz, false), do: :ok

  defp velocity(tid, tz, true) do
    case Fraud.international_attempt(tid, tz) do
      :ok -> :ok
      {:blocked, rule} -> refuse(tid, :fraud_block, "OUTGOING_CALL_BARRED", rule)
    end
  end

  defp over?(nil, _key), do: false
  defp over?(cap, key), do: count(key) >= cap

  defp refuse(tid, limit, cause, detail \\ nil) do
    QPBX.Core.audit(@actor, "call.refused", nil, %{tenant_id: tid, limit: limit, detail: detail})

    Events.publish(%LimitReached{
      tenant_id: tid,
      limit: to_string(limit),
      detail: detail,
      at: DateTime.utc_now()
    })

    {:reject, cause}
  end
end
