defmodule QPBX.Telephony.ReachSweep do
  @moduledoc """
  Every ten minutes, on the cell's leader: a Reach call cut off with its server (its job or its
  call process is gone) is ended as failed, so the company hears about it and its
  `external_id` can be called again.
  """
  use Oban.Worker, queue: :reach, max_attempts: 1
  import Ecto.Query
  alias QPBX.{Reach, Repo}

  @registry QPBX.Telephony.Registry
  @grace_seconds 120

  @impl Oban.Worker
  def perform(_job) do
    for call <- Reach.open(DateTime.add(DateTime.utc_now(), -@grace_seconds)), lost?(call) do
      outcome = if call.status == "answered", do: :answered, else: :failed

      Reach.step(call.id, :ended, %{
        outcome: outcome,
        reason: "the server stopped during the call"
      })
    end

    :ok
  end

  defp lost?(%{status: "answered", call_id: id}), do: Registry.lookup(@registry, id) == []

  defp lost?(%{id: id}) do
    not Repo.exists?(
      from j in Oban.Job,
        where:
          j.worker == "QPBX.Telephony.ReachDial" and
            j.state in ["available", "scheduled", "retryable", "executing"] and
            fragment("?->>'reach_id'", j.args) == ^id
    )
  end
end
