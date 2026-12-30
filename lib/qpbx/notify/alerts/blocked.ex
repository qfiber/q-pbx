defmodule QPBX.Notify.Alerts.Blocked do
  @moduledoc "Every five minutes: alerts about blocked addresses that are over (`QPBX.Notify.Alerts.resolve_blocked/0`)."
  use Oban.Worker, queue: :notify, max_attempts: 1

  @impl true
  def perform(_job), do: QPBX.Notify.Alerts.resolve_blocked()
end
