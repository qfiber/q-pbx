defmodule QPBX.Telephony.Callbacks.Scheduler do
  @moduledoc """
  Once per cell (`Telephony.control_children/0`): every second, each queue callback that is due and
  has no process gets one (`Callbacks.Turn`, under `Callbacks.Turns`). The callbacks wait in the
  database, so a restart or another leader goes on where this one stopped.
  """
  use GenServer
  require Logger
  alias QPBX.Telephony.Callbacks
  alias QPBX.Telephony.Callbacks.Turn

  @every 1_000
  @turns QPBX.Telephony.Callbacks.Turns

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    Process.send_after(self(), :tick, @every)
    {:ok, nil}
  end

  @impl true
  def handle_info(:tick, s) do
    tick()
    Process.send_after(self(), :tick, @every)
    {:noreply, s}
  end

  @doc false
  def tick do
    for c <- Callbacks.due(DateTime.utc_now()),
        not Turn.running?(c.id),
        do: Task.Supervisor.start_child(@turns, Turn, :run, [c])

    :ok
  rescue
    e -> Logger.error("queue callbacks: #{Exception.message(e)}")
  end
end
