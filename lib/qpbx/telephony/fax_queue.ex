defmodule QPBX.Telephony.FaxQueue do
  @moduledoc """
  The Oban queue `fax`, on the cell's leader only (a child of `QPBX.Telephony.control_children/0`):
  sending a fax drives a media server, which only the leader does. Started here when this server
  becomes the leader, stopped when it stops being one. A try cut off with its leader is put back
  by Oban's Lifeline and runs again on the next one (`QPBX.Telephony.FaxSend`).

  Oban starts a queue on a signal through PostgreSQL, lost when its listening connection is not
  up yet (the application starting), so it is asked again until the queue runs.
  """
  use GenServer

  @limit 2

  def start_link(_), do: GenServer.start_link(__MODULE__, nil)

  @impl true
  def init(nil) do
    Process.flag(:trap_exit, true)
    start_queue()
    {:ok, nil}
  end

  @impl true
  def handle_info(:check, nil) do
    if is_nil(Oban.check_queue(queue: :fax)), do: start_queue()
    {:noreply, nil}
  end

  def handle_info(_msg, nil), do: {:noreply, nil}

  # Starting a queue that runs does nothing.
  defp start_queue do
    Oban.start_queue(queue: :fax, limit: @limit, local_only: true)
    Process.send_after(self(), :check, 1_000)
  end

  @impl true
  def terminate(_reason, _) do
    # Raises for a queue that never ran.
    if Oban.check_queue(queue: :fax), do: Oban.stop_queue(queue: :fax, local_only: true)
  end
end
