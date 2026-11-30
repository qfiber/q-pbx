defmodule QPBX.Telephony.Trace.Prune do
  @moduledoc "Hourly: SIP messages older than each tenant's `sip_trace_days` go (`QPBX.Telephony.Traces.prune/0`)."
  use Oban.Worker, queue: :calls, max_attempts: 3

  @impl true
  def perform(_job) do
    QPBX.Telephony.Traces.prune()
    :ok
  end
end
