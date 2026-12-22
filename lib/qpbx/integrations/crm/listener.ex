defmodule QPBX.Integrations.Crm.Listener do
  @moduledoc """
  Subscribes to call records (`CallRecorded`) and hands each to
  `QPBX.Integrations.Crm.dispatch/1`. Once per cell; a failure on one record is logged without
  losing the next.
  """
  use GenServer
  require Logger

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    QPBX.Events.subscribe(QPBX.Events.CallRecorded)
    {:ok, nil}
  end

  @impl true
  def handle_info({:event, event}, state) do
    QPBX.Integrations.Crm.dispatch(event)
    {:noreply, state}
  rescue
    e ->
      Logger.error("crm: call not queued: #{Exception.message(e)}")
      {:noreply, state}
  end
end
