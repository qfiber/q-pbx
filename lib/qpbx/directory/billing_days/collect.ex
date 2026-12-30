defmodule QPBX.Directory.BillingDays.Collect do
  @moduledoc "Oban worker (cron, hourly): the cells' days for billing, on a directory (`QPBX.Directory.BillingDays`)."
  # One round at a time.
  use Oban.Worker,
    queue: :calls,
    max_attempts: 1,
    unique: [period: :infinity, states: [:available, :scheduled, :executing, :retryable]]

  @impl true
  def perform(_job), do: QPBX.Directory.BillingDays.collect()
end
