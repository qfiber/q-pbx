defmodule QPBX.Telephony.LeaderQueue do
  @moduledoc """
  An Oban queue (`fax`, `reach`) on the cell's leader only (a child of
  `QPBX.Telephony.control_children/0`): its jobs drive a media server, which only the leader does.
  Started as `{LeaderQueue, {queue, limit}}` when this server
  becomes the leader, stopped when it stops being one. A fax try cut off with its leader is put
  back by Oban's Lifeline and runs again on the next one (`QPBX.Telephony.FaxSend`).

  Oban starts a queue on a signal through PostgreSQL, lost when its listening connection is not
  up yet (the application starting), so it is asked again until the queue runs.
  """
  use GenServer

  def child_spec({queue, _limit} = arg),
    do: %{id: {__MODULE__, queue}, start: {__MODULE__, :start_link, [arg]}, shutdown: 5_000}

  def start_link({_queue, _limit} = arg), do: GenServer.start_link(__MODULE__, arg)

  @impl true
  def init(arg) do
    Process.flag(:trap_exit, true)
    start_queue(arg)
    {:ok, arg}
  end

  @impl true
  def handle_info(:check, {queue, _} = arg) do
    if is_nil(Oban.check_queue(queue: queue)), do: start_queue(arg)
    {:noreply, arg}
  end

  def handle_info(_msg, arg), do: {:noreply, arg}

  # Starting a queue that runs does nothing.
  defp start_queue({queue, limit}) do
    Oban.start_queue(queue: queue, limit: limit, local_only: true)
    Process.send_after(self(), :check, 1_000)
  end

  @impl true
  def terminate(_reason, {queue, _}) do
    # Raises for a queue that never ran.
    if Oban.check_queue(queue: queue), do: Oban.stop_queue(queue: queue, local_only: true)
  end
end
