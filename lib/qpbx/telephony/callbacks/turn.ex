defmodule QPBX.Telephony.Callbacks.Turn do
  @moduledoc """
  One queue callback's process, from when it is due: it waits in the queue as the caller would
  (`QPBX.Telephony.Queues`), in the place they left. Offered an agent, who is then kept for it, it
  calls the caller (`QPBX.Telephony.Placed`). Answered, the call's own process takes the place and
  the agent (`Callbacks.taken/1`); this one stays until that call ends. Not answered: again after
  the queue's gap, or given up after its tries.
  """
  require Logger
  alias QPBX.Telephony.{Callbacks, Placed, Queues}

  @registry QPBX.Telephony.Registry
  # How often a waiting one looks whether its queue is still there and it is not too old.
  @look 30_000
  # An answered call parks and its process starts within this.
  @take 20_000

  def running?(id), do: Registry.lookup(@registry, {:callback, id}) != []

  def run(c) do
    # One at a time for a callback.
    with {:ok, _} <- Registry.register(@registry, {:callback, c.id}, nil),
         {:ok, queue} <- current(c) do
      info = %{
        turn: c.id,
        call_id: c.call_uuid,
        caller: c.callback_number,
        since: c.joined_at
      }

      {:ok, engine} = Queues.join(queue, c.tenant_id, info)
      wait(c, Process.monitor(engine))
    end

    :ok
  end

  # The queue as it is now; a callback nobody can take any more is over.
  defp current(c) do
    queue = Callbacks.queue(c)

    cond do
      is_nil(queue) ->
        Callbacks.failed(c.id, "queue_removed", nil)

      DateTime.diff(DateTime.utc_now(), c.callback_requested_at, :hour) >=
          queue.callback_max_hours ->
        Callbacks.failed(c.id, "expired", queue.name)

      true ->
        {:ok, queue}
    end
  end

  defp wait(c, engine) do
    receive do
      {:queue_offer, _agents} ->
        with {:ok, queue} <- current(c), do: call(c, queue)

      # The queues' process restarted: the scheduler starts this again, in the same place.
      {:DOWN, ^engine, :process, _, _} ->
        :ok
    after
      @look -> with {:ok, _} <- current(c), do: wait(c, engine)
    end
  end

  defp call(c, queue) do
    Logger.info("queue #{queue.name}: calling back #{c.callback_number}")

    placed = %{
      id: c.id,
      tenant_id: c.tenant_id,
      number: c.callback_number,
      from: c.callback_from,
      ring_seconds: queue.callback_ring_seconds,
      extension: not String.starts_with?(c.callback_number, "+"),
      label: "Queue callback",
      vars: [qpbx_callback: c.id, qpbx_callback_queue: queue.id],
      dialling: fn -> Callbacks.dialling(c.id) end
    }

    case Placed.dial(placed) do
      :answered ->
        talk()
        if Callbacks.waiting?(c.id), do: missed(c, queue, "no_answer")

      :full ->
        Callbacks.again(c.id, queue)

      {:refused, why} ->
        Logger.info("queue #{queue.name}: no call back to #{c.callback_number}: #{why}")
        Callbacks.failed(c.id, "refused", queue.name)

      {outcome, _cause} ->
        missed(c, queue, Atom.to_string(outcome))
    end
  end

  # Until the answered call ends; it says itself how (QueueFlow).
  defp talk do
    receive do
      {:taken, pid} ->
        ref = Process.monitor(pid)

        receive do
          {:DOWN, ^ref, :process, _, _} -> :ok
        end
    after
      @take -> :ok
    end
  end

  defp missed(c, queue, reason) do
    if c.callback_tried + 1 >= queue.callback_tries,
      do: Callbacks.failed(c.id, reason, queue.name),
      else: Callbacks.again(c.id, queue)
  end
end
