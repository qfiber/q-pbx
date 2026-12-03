defmodule QPBX.Telephony.Recordings.Prune do
  @moduledoc "Daily: recordings past each tenant's retention go (`QPBX.Telephony.Recordings.prune/0`)."
  use Oban.Worker, queue: :calls, max_attempts: 3

  @impl true
  def perform(_job) do
    QPBX.Telephony.Recordings.prune()
    :ok
  end
end
