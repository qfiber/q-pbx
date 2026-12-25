defmodule QPBX.Directory.Heartbeat do
  @moduledoc """
  A cell's heartbeat to its directory, once a minute on the cell's leader (`QPBX.Core.Leader`);
  not started on an installation that joined none. Nothing calls or waits for this process, so a
  directory that is down or slow holds up only the next heartbeat.
  """
  # Killed at once on shutdown: a request on its way would hold up the leader's hand-over.
  use GenServer, shutdown: :brutal_kill
  require Logger
  alias QPBX.Directory.Membership

  @first 5_000
  @interval 60_000

  def start_link(_), do: if(joined?(), do: GenServer.start_link(__MODULE__, nil), else: :ignore)

  @impl true
  def init(nil) do
    Process.send_after(self(), :beat, @first)
    {:ok, nil}
  end

  # Never a crash: enough of them would end the leader's other children too.
  @impl true
  def handle_info(:beat, state) do
    try do
      Membership.beat()
    rescue
      e -> Logger.error("directory heartbeat: #{Exception.message(e)}")
    end

    Process.send_after(self(), :beat, @interval)
    {:noreply, state}
  end

  # Not known while the database is away: started then, and each heartbeat looks again.
  defp joined? do
    Membership.get() != nil
  rescue
    _ -> true
  end
end
