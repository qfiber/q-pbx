defmodule QPBX.Telephony.Callbacks do
  @moduledoc """
  Queue callbacks (#53): a caller waiting in a queue asks to be called back in their turn and hangs
  up (`QPBX.Telephony.CallbackFlow`). The callback is on the row of their wait (`QueueCall`,
  `callback_status` `waiting`), so it outlives a restart. `Callbacks.Scheduler` gives each one due a
  process (`Callbacks.Turn`) that keeps the caller's place in the queue, by when they first joined,
  and calls them when an agent is free; that call then takes the place over
  (`QPBX.Telephony.QueueFlow`). Each step is a `QueueEvent`.
  """
  import Ecto.Query
  require Logger
  alias QPBX.Events
  alias QPBX.Events.QueueEvent
  alias QPBX.Repo
  alias QPBX.Telephony.{Cache, QueueCall}

  @registry QPBX.Telephony.Registry

  @doc """
  A caller's wait (`wait`: the row's fields) ends with a callback to `number`, shown `from`. Their
  earlier one to the same number from the same queue stays the only one.
  """
  def request(queue, wait, number, from) do
    now = DateTime.utc_now()

    asked =
      if Repo.exists?(where(waiting(), queue_id: ^queue.id, callback_number: ^number)),
        do: %{},
        else: %{
          callback_status: "waiting",
          callback_number: number,
          callback_from: from,
          callback_requested_at: now,
          callback_next_at: now
        }

    row = Map.merge(wait, %{left_at: now, outcome: "callback_requested"})
    c = %QueueCall{} |> struct!(row) |> struct!(asked) |> Repo.insert!()
    publish(%{c | callback_number: number}, "callback_requested", queue.name)
    {:ok, c}
  end

  @doc "The callbacks to take up now: waiting, not before their next try."
  def due(now) do
    moving = QPBX.Core.moving_tenants()
    Repo.all(where(waiting(), [c], c.callback_next_at <= ^now and c.tenant_id not in ^moving))
  end

  @doc "A queue's waiting callbacks, in their order."
  def list(tenant_id, queue_id) do
    waiting()
    |> where(tenant_id: ^tenant_id, queue_id: ^queue_id)
    |> order_by(:joined_at)
    |> Repo.all()
  end

  def waiting?(id), do: Repo.exists?(where(waiting(), id: ^id))

  @doc "When the caller of a callback first joined the queue."
  def joined_at(id),
    do: Repo.one(from c in QueueCall, where: c.id == ^id, select: c.joined_at)

  defp waiting, do: where(QueueCall, callback_status: "waiting")

  @doc "The caller is being called: a try."
  def dialling(id), do: change(id, inc: [callback_tried: 1])

  @doc "Not now: again after the queue's gap."
  def again(id, queue) do
    next = DateTime.add(DateTime.utc_now(), queue.callback_retry_minutes, :minute)
    change(id, set: [callback_next_at: next])
  end

  @doc "An agent and the caller are connected; `fields` of the row (the agent, who missed it)."
  def answered(id, fields, queue_name), do: finish(id, "answered", fields, queue_name)

  @doc "Given up, for `reason` (`QueueCall`)."
  def failed(id, reason, fields \\ [], queue_name),
    do: finish(id, "failed", [{:callback_reason, reason} | fields], queue_name)

  # Once: what is over already stays as it is.
  defp finish(id, status, fields, queue_name) do
    fields = [callback_status: status, left_at: DateTime.utc_now()] ++ fields

    with {1, [c]} <- change(id, set: fields), do: publish(c, "callback_" <> status, queue_name)
    :ok
  end

  defp change(id, changes),
    do: waiting() |> where(id: ^id) |> select([c], c) |> Repo.update_all(changes)

  @doc "The call back is answered: its process has the caller now (`Callbacks.Turn` waits for it)."
  def taken(id) do
    for {pid, _} <- Registry.lookup(@registry, {:callback, id}), do: send(pid, {:taken, self()})
    :ok
  end

  @doc "The queue of a callback as it is now, or nil (removed, or its company)."
  def queue(%QueueCall{tenant_id: tid, queue_id: qid}) do
    t = Cache.tenant(tid)
    Enum.find((t && t.queues) || [], &(&1.id == qid))
  end

  defp publish(c, type, queue_name) do
    now = DateTime.utc_now()

    Events.publish(%QueueEvent{
      type: type,
      tenant_id: c.tenant_id,
      queue_id: c.queue_id,
      queue_name: queue_name,
      call_id: c.callback_call_uuid || c.call_uuid,
      caller: c.caller_number,
      agent_extension_id: c.agent_extension_id,
      waited_seconds: DateTime.diff(now, c.joined_at),
      callback_number: c.callback_number,
      reason: c.callback_reason,
      at: now
    })
  end
end
