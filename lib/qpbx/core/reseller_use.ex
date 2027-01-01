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
    # Not the copy of one that moved to another cell, which counts it.
    tenants = from t in Tenant, where: t.reseller_id in ^ids and is_nil(t.moved_to)
    gone = from t in Tenant, where: not is_nil(t.moved_to), select: t.id
    extensions = from t in tenants, join: e in Extension, on: e.tenant_id == t.id

    numbers =
      from d in Did,
        where: d.reseller_id in ^ids,
        where: is_nil(d.tenant_id) or d.tenant_id not in subquery(gone)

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

  @doc """
  Every reseller here with its limit of calls at once and its share of it in this cell (nil: never told one), the number of
  the directory's last raise and its `proof`, and whether it is the directory's (`copied`).
  """
  @spec call_shares() :: [map()]
  def call_shares do
    Repo.all(
      from r in Reseller,
        order_by: r.id,
        select: %{
          id: r.id,
          limit: r.max_concurrent_calls,
          share: r.calls_share,
          grant: r.calls_grant,
          proof: r.calls_proof,
          copied: r.from_directory and is_nil(r.directory_removed_at)
        }
    )
  end

  @doc "Keeps a copy's new share if it still has the one it `had`: whether it did."
  @spec put_call_share(map(), map()) :: boolean()
  def put_call_share(had, %{share: share, grant: grant, proof: proof}) do
    same =
      from r in Reseller,
        where: r.id == ^had.id and r.from_directory and is_nil(r.directory_removed_at),
        where: r.calls_grant == ^had.grant,
        where: fragment("? IS NOT DISTINCT FROM ?", r.calls_share, ^had.share)

    # Most answers change nothing.
    set = [calls_share: share, calls_grant: grant, calls_proof: proof]

    (had.share == share and had.grant == grant and had.proof == proof) or
      match?({1, _}, Repo.update_all(same, set: set))
  end

  @doc "The directory's numbers start again: after a cell joined one, which may know it as a new cell."
  @spec joined() :: :ok
  def joined do
    copies = from r in Reseller, where: r.from_directory
    Repo.update_all(copies, set: [calls_grant: 0, calls_proof: nil])
    :ok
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
