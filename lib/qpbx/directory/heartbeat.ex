defmodule QPBX.Directory.Heartbeat do
  @moduledoc """
  A cell's heartbeat to its directory, once a minute on the cell's leader (`QPBX.Core.Leader`);
  not started on an installation that joined none. Nothing calls or waits for this process, so a
  directory that is down or slow holds up only the next heartbeat. With each it starts the
  reconciliation of the cell's names, in a process of its own, unless one still runs.
  """
  # Killed at once on shutdown: a request on its way would hold up the leader's hand-over.
  use GenServer, shutdown: :brutal_kill
  require Logger
  alias QPBX.Directory.{Membership, Reservations, Settings}

  @first 5_000
  @interval 60_000

  def start_link(_), do: if(joined?(), do: GenServer.start_link(__MODULE__, nil), else: :ignore)

  @impl true
  def init(nil) do
    Settings.started()
    Process.send_after(self(), :beat, @first)
    {:ok, nil}
  end

  @impl true
  def handle_info(:beat, reconciling) do
    safely(&Membership.beat/0)
    Process.send_after(self(), :beat, @interval)
    {:noreply, reconcile(reconciling)}
  end

  # Linked: it ends with this process, when the cell's leader changes.
  defp reconcile(pid) do
    if is_pid(pid) and Process.alive?(pid),
      do: pid,
      else: spawn_link(fn -> safely(&Reservations.reconcile/0) end)
  end

  # Never a crash: enough of them would end the leader's other children too.
  defp safely(fun) do
    fun.()
  catch
    kind, reason -> Logger.error("directory: #{Exception.format_banner(kind, reason)}")
  end

  # Not known while the database is away: started then, and each heartbeat looks again.
  defp joined? do
    Membership.get() != nil
  rescue
    _ -> true
  end
end
