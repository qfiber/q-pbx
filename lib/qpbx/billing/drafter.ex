defmodule QPBX.Billing.Drafter do
  @moduledoc "Oban worker (cron, daily): last month's drafts, once (`QPBX.Billing.Statements.draft_last_month/1`)."
  use Oban.Worker, queue: :calls, max_attempts: 3

  @impl true
  def perform(_job) do
    with {:ok, _} <- QPBX.Billing.Statements.draft_last_month(), do: :ok
  end
end
