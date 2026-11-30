defmodule QPBX.Fax.Prune do
  @moduledoc "Daily: faxes older than their box's retention go (`QPBX.Fax.prune/0`)."
  use Oban.Worker, queue: :fax, max_attempts: 3

  @impl true
  def perform(_job) do
    QPBX.Fax.prune()
    :ok
  end
end
