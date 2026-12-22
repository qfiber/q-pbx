defmodule QPBX.Integrations.Crm.Prune do
  @moduledoc "Oban worker, daily (cron): deletes CRM call logs older than 30 days."
  use Oban.Worker, queue: :crm, max_attempts: 3

  @impl Oban.Worker
  def perform(_job) do
    {:ok, _} = QPBX.Integrations.Crm.prune(30)
    :ok
  end
end
