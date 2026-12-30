defmodule QPBX.Billing.Claims do
  @moduledoc """
  On a directory: months a cell says are billed here though they are from before the directory knew it (invited anew under
  another name). Only its word stands for them, so a platform admin accepts them, and they are asked for like any other,
  or refuses them: the cell is told that they are its own to bill. Until then they are on no statement and hold none up.
  """
  import Ecto.Query
  alias QPBX.Billing.Source
  alias QPBX.{Core, Repo}

  @type t :: %{id: String.t(), name: String.t(), months: [Date.t()]}

  @doc "The cells with such months nobody has decided about, oldest month first."
  @spec list() :: [t()]
  def list do
    from(s in Source.undecided(), order_by: [s.cell, s.cell_id, s.month])
    |> Repo.all()
    |> Enum.chunk_by(& &1.cell_id)
    |> Enum.map(fn [s | _] = all ->
      %{id: s.cell_id, name: s.cell, months: Enum.map(all, & &1.month)}
    end)
  end

  @doc "Accepts a cell's, audited. `from`: the first one the admin saw (ISO 8601); `{:error, :changed}` when it is another by now."
  @spec accept(String.t(), String.t(), term()) :: {:ok, t()} | {:error, :changed}
  def accept(cell_id, from, actor),
    do: decide(cell_id, from, actor, "billing.months_accepted", claimed: false, drafted: false)

  @doc "Refuses them, audited, the same way."
  @spec refuse(String.t(), String.t(), term()) :: {:ok, t()} | {:error, :changed}
  def refuse(cell_id, from, actor),
    do: decide(cell_id, from, actor, "billing.months_refused", elsewhere: true)

  defp decide(cell_id, from, actor, action, set) do
    Repo.transaction(fn ->
      claim =
        Enum.find(list(), &(&1.id == cell_id and Date.to_iso8601(hd(&1.months)) == from)) ||
          Repo.rollback(:changed)

      all =
        from s in Source.undecided(), where: s.cell_id == ^cell_id and s.month in ^claim.months

      Repo.update_all(all, set: set)

      {:ok, _} =
        Core.audit(actor, action, nil, %{
          cell: claim.name,
          months: Enum.map(claim.months, &Date.to_iso8601/1)
        })

      claim
    end)
  end

  @doc "The month before which the cell bills itself, as an admin refused those before; nil: none refused."
  @spec own_before(String.t()) :: Date.t() | nil
  def own_before(cell_id) do
    refused = from s in Source, where: s.cell_id == ^cell_id and s.claimed and s.elsewhere
    last = Repo.one(from s in refused, select: max(s.month))
    last && Date.shift(last, month: 1)
  end
end
