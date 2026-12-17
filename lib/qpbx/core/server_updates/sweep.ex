defmodule QPBX.Core.ServerUpdates.Sweep do
  @moduledoc "Every five minutes, and after \"Check for updates\": `ServerUpdates.sweep/0`."
  use Oban.Worker, queue: :notify, max_attempts: 1
  alias QPBX.Core.ServerUpdates

  @impl true
  def perform(_job), do: ServerUpdates.sweep()
end
