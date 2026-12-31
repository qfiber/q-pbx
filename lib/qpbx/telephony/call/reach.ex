defmodule QPBX.Telephony.Call.Reach do
  @moduledoc """
  A call placed for a company (`QPBX.Telephony.Placed`) once answered, for the call process: a
  Reach call (the menu it gets, its steps told to `QPBX.Reach`) or a queue callback (#53: the queue
  it goes to), and what the outside leg costs: that leg is the call itself here, not one it dials,
  so its minutes, outbound slot and time cap are kept in `call.reach` (`%{id, ivr_id, prompt_id,
  callback, queue_id, from, class, left, since}`; `id`: the Reach call's, nil for a callback; no
  `class`: a call to an extension, which costs nothing outside). Every function leaves a call
  of another kind as it is.
  """
  require Logger
  import QPBX.Telephony.Call.Limits, only: [safe_tenant: 1]
  alias QPBX.Telephony.{Admission, Cache, Destinations, Usage, UsageAlerts}
  alias QPBX.Telephony.ESL.Connection
  alias QPBX.Telephony.Router.Carrier

  @doc "From the channel's variables (no SIP request can set a qpbx_* one); nil for another call."
  def from_event(%{"variable_qpbx_placed" => _} = e) do
    %{
      id: e["variable_qpbx_reach"],
      callback: e["variable_qpbx_callback"],
      queue_id: e["variable_qpbx_callback_queue"],
      ivr_id: e["variable_qpbx_reach_ivr"],
      prompt_id: e["variable_qpbx_reach_prompt"],
      from: e["variable_qpbx_caller"],
      class: e["variable_qpbx_reach_class"],
      left: left(e["variable_qpbx_reach_left"]),
      since: DateTime.utc_now()
    }
  end

  def from_event(_), do: nil

  @doc "Who a call is from, for its events and record: the company's number on one it placed."
  def from(%{reach: %{from: number}}), do: number
  def from(call), do: call.caller

  @doc "`outbound`, or `internal` for a test call to an extension; nil for a call of another kind."
  def direction(%{reach: %{class: nil}}), do: "internal"
  def direction(%{reach: %{}}), do: "outbound"
  def direction(_call), do: nil

  defp left(nil), do: nil
  defp left(v), do: String.to_integer(v)

  @doc """
  The menu, the person who answered as its caller; the recording for this call as its greeting. Or,
  for a callback, their place in the queue (`QPBX.Telephony.QueueFlow`).
  """
  def action(%{reach: %{callback: id} = r} = call, ctx) when is_binary(id) do
    %{type: "queue", id: r.queue_id, number: nil}
    |> Destinations.route(caller(call, ctx.tenant), ctx, 0, r.from)
    |> then(&if(&1.op == :queue, do: Map.put(&1, :callback, id), else: &1))
  end

  def action(%{reach: r} = call, ctx) do
    %{type: "ivr", id: r.ivr_id, number: nil}
    |> Destinations.route(caller(call, ctx.tenant), ctx, 0, r.from)
    |> then(&if(r.prompt_id && &1.op == :ivr, do: Map.put(&1, :greeting, r.prompt_id), else: &1))
  end

  @doc """
  The person called, as phones the call goes on to show them: as a caller from outside. A call out
  again shows the company's number.
  """
  def caller(%{reach: r, caller: number}, t),
    do: %{(number |> Carrier.caller_from(t.rule) |> Carrier.named(t)) | external: r.from}

  @doc "The call process has it (admitted before it was dialled): its slots, its time, its step."
  def answered(%{call: %{reach: %{id: id}}} = s) do
    # A callback's own process stays with the call and keeps its slots (`Callbacks.Turn`).
    if id, do: slots(s)

    # FreeSWITCH copies the caller's sip_h_* to every phone the call then rings: with this one
    # Kamailio would send them all to the carrier, and they would show the carrier's asserted number.
    for unset <- ["sip_h_X-QPBX-Trunk-Edge", "sip_h_P-Asserted-Identity"],
        do: Connection.execute(s.call.uuid, "unset", unset, Ecto.UUID.generate())

    cap(s)
    step(s, id, :answered, %{call_id: s.call.uuid})
  end

  def answered(s), do: s

  defp slots(%{tenant_id: tid} = s) do
    reseller = safe_tenant(tid)[:reseller]
    Admission.join({:total, tid})
    if reseller, do: Admission.join({:reseller, reseller.id})
    if s.call.reach.class, do: Admission.join({:out, tid})
  end

  @doc "The call ends when the plan's minutes do (again after a transfer, which cancels it)."
  def cap(%{call: %{uuid: uuid, reach: %{left: left, since: since}}} = s) when is_integer(left) do
    seconds = max(left - DateTime.diff(DateTime.utc_now(), since), 1)
    Connection.execute(uuid, "sched_hangup", "+#{seconds} ALLOTTED_TIMEOUT", Ecto.UUID.generate())
    s
  end

  def cap(s), do: s

  @doc "A key pressed in a menu (nil: none was)."
  def key(%{call: %{reach: %{id: id}}, ivr: %{ivr: ivr}} = s, key, valid) when is_binary(key),
    do: step(s, id, :key, %{ivr_id: ivr.id, menu: ivr.name, key: key, valid: valid})

  def key(s, _key, _valid), do: s

  @doc """
  A key that says "do not call again" (`QPBX.Core.Ivr.Option`), on any call in the menu: the
  number called, or the caller's. One without a number, or one of our own phones, is left.
  """
  def opt_out(%{ivr: %{ivr: ivr}, caller_ext: nil} = s, key) when is_binary(key) do
    if Enum.any?(ivr.options, &(&1.key == key and &1.opt_out)) do
      scope = %QPBX.Core.Scope{kind: :tenant, tenant_id: s.tenant_id}
      number = s.call.caller

      case QPBX.Reach.add_opt_out(scope, %{number: number}, "menu", {:system, "menu"}) do
        {:ok, _} -> :ok
        _ -> Logger.info("call #{s.call.uuid}: no number to take off Reach: #{inspect(number)}")
      end
    end

    s
  rescue
    e ->
      Logger.error("call #{s.call.uuid}: opt-out not recorded: #{Exception.message(e)}")
      s
  end

  def opt_out(s, _key), do: s

  def connected(%{call: %{reach: %{id: id}}} = s, target),
    do: step(s, id, :connected, %{target: target})

  def connected(s, _target), do: s

  @doc "Hung up: the result, and the outside leg's minutes."
  def ended(%{call: %{reach: %{id: id} = r}} = s, e) do
    seconds = DateTime.diff(DateTime.utc_now(), r.since)
    used(s.tenant_id, r, seconds)
    step(s, id, :ended, %{outcome: :answered, reason: e["Hangup-Cause"]})
  end

  def ended(s, _e), do: s

  defp used(_tid, %{class: nil}, _seconds), do: :ok

  defp used(tid, r, seconds) do
    Usage.add(tid, r.class, seconds, r.since)
    snapshot = seconds > 0 && Cache.tenant(tid)
    if snapshot, do: UsageAlerts.after_call(snapshot, seconds)
  rescue
    e -> Logger.error("reach call #{r.id}: usage not recorded: #{Exception.message(e)}")
  end

  defp step(s, nil, _type, _data), do: s

  # The call goes on whatever happens to its record.
  defp step(s, id, type, data) do
    QPBX.Reach.step(id, type, data)
    s
  rescue
    e ->
      Logger.error("reach call #{id}: #{type} not recorded: #{Exception.message(e)}")
      s
  end
end
