defmodule QPBX.Notify.CellAlerts.Prune do
  @moduledoc "Daily: a directory's old alerts of its cells go (`QPBX.Notify.CellAlerts.prune/0`)."
  use Oban.Worker, queue: :notify, max_attempts: 3

  @impl true
  def perform(_job) do
    QPBX.Notify.CellAlerts.prune()
    :ok
  end
end
