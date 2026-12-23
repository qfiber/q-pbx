defmodule QPBX.Billing.Recorder do
  @moduledoc "Oban worker (cron, hourly): the companies' days for billing (`QPBX.Billing.Day.record/1`)."
  use Oban.Worker, queue: :calls, max_attempts: 3

  @impl true
  def perform(_job), do: QPBX.Billing.Day.record()
end
