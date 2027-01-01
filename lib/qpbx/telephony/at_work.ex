defmodule QPBX.Telephony.AtWork do
  @moduledoc """
  Whether a company has calls or faxes on their way, before it is paused to move (`QPBX.Moves`): what ends after the last copy
  would miss in the new cell. Emergency calls do not count and are never ended. Runs on the leader.
  """
  import Ecto.Query
  alias QPBX.Core.Scope
  alias QPBX.{Fax, Reach, Repo}
  alias QPBX.Telephony.Call.Emergency
  alias QPBX.Telephony.{ClickToCall, FaxSend, Wakeups}

  @doc "How many."
  @spec count(String.t()) :: non_neg_integer()
  def count(tid), do: length(calls(tid)) + faxes(tid) + Reach.dialling(tid) + Wakeups.ringing(tid)

  @doc "Ends its calls."
  @spec end_calls(String.t()) :: :ok
  def end_calls(tid) do
    for c <- calls(tid), do: ClickToCall.hangup(scope(tid), c.call_id, {:system, "directory"})
    :ok
  end

  defp calls(tid), do: tid |> scope() |> ClickToCall.list() |> Enum.reject(&Emergency.private?/1)

  # Being sent, or received and not stored yet.
  defp faxes(tid) do
    sending =
      from j in Oban.Job,
        where: j.worker == "QPBX.Telephony.FaxSend" and j.state == "executing",
        select: fragment("?->>'fax_id'", j.args)

    received =
      from j in Oban.Job,
        where:
          j.worker == "QPBX.Fax.ReceiveJob" and
            j.state in ~w(available executing scheduled retryable),
        where: fragment("?->>'tenant_id'", j.args) == ^tid

    Fax.count_of(tid, Repo.all(sending)) + Repo.aggregate(received, :count)
  end

  @doc "In the new cell: its faxes that wait to be sent are queued here, in the caller's transaction."
  @spec take_up(String.t()) :: :ok
  def take_up(tid) do
    for id <- Fax.waiting(tid), do: {:ok, _} = FaxSend.queue(id)
    :ok
  end

  defp scope(tid), do: %Scope{kind: :tenant, tenant_id: tid}
end
