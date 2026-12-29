defmodule QPBX.Directory.Passes.Prune do
  @moduledoc "Daily: old passes go (`QPBX.Directory.Passes.prune/0`)."
  use Oban.Worker, queue: :notify, max_attempts: 3

  @impl true
  def perform(_job) do
    QPBX.Directory.Passes.prune()
    :ok
  end
end
