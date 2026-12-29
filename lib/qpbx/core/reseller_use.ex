defmodule QPBX.Core.ResellerUse do
  @moduledoc """
  How much of its limits a reseller uses: its companies, their extensions and the numbers in its pool. In a cell
  of a directory also what it has in the other cells, as the directory said last (`elsewhere_*` of its row).
  """
  import Ecto.Query
  alias QPBX.Core.{Did, Extension, Reseller, Tenant}
  alias QPBX.Repo

  @type t :: %{
          tenants: non_neg_integer(),
          extensions: non_neg_integer(),
          numbers: non_neg_integer()
        }

  @doc "What each of these resellers has in this installation."
  @spec here([String.t()]) :: %{String.t() => t()}
  def here(ids) do
    tenants = from t in Tenant, where: t.reseller_id in ^ids
    extensions = from t in tenants, join: e in Extension, on: e.tenant_id == t.id
    numbers = from d in Did, where: d.reseller_id in ^ids

    for {kind, of} <- [tenants: tenants, extensions: extensions, numbers: numbers],
        {id, n} <-
          Repo.all(from r in of, group_by: r.reseller_id, select: {r.reseller_id, count()}),
        reduce: Map.new(ids, &{&1, %{tenants: 0, extensions: 0, numbers: 0}}) do
      use -> put_in(use[id][kind], n)
    end
  end

  @doc "What it has in the other cells."
  @spec elsewhere(Reseller.t()) :: t()
  def elsewhere(%Reseller{} = r),
    do: %{
      tenants: r.elsewhere_tenants,
      extensions: r.elsewhere_extensions,
      numbers: r.elsewhere_numbers
    }

  @doc "Ids of the directory's resellers here, which a heartbeat counts."
  @spec copied() :: [String.t()]
  def copied do
    Repo.all(
      from r in Reseller,
        where: r.from_directory and is_nil(r.directory_removed_at),
        order_by: r.id,
        select: r.id
    )
  end

  @doc "Keeps what the directory says these copies have in the other cells."
  @spec put_elsewhere(%{String.t() => t()}) :: :ok
  def put_elsewhere(uses) do
    copies = from r in Reseller, where: r.from_directory and r.id in ^Map.keys(uses)

    for r <- Repo.all(copies), elsewhere(r) != uses[r.id] do
      %{tenants: t, extensions: e, numbers: n} = uses[r.id]
      set = [elsewhere_tenants: t, elsewhere_extensions: e, elsewhere_numbers: n]
      Repo.update_all(from(c in copies, where: c.id == ^r.id), set: set)
    end

    :ok
  end
end
