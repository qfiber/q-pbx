defmodule QPBX.Core.AgentChanges.Prune do
  @moduledoc "Hourly: expired agent changes lose their body (`QPBX.Core.AgentChanges.prune/0`)."
  use Oban.Worker, queue: :notify, max_attempts: 3

  @impl true
  def perform(_job), do: QPBX.Core.prune_agent_changes()
end
