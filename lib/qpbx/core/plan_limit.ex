defmodule QPBX.Core.PlanLimit do
  @moduledoc """
  As many records of a kind as the company's plan allows (`QPBX.Core.effective_limits/1`). Both
  functions run in the transaction that adds the record: the tenant's row stays locked until it ends, so
  parallel requests cannot pass the limit.
  """
  import Ecto.Query
  alias Ecto.Changeset
  alias QPBX.Core.Tenant
  alias QPBX.Repo

  @doc "The tenant, its row locked."
  @spec lock(String.t()) :: Tenant.t()
  def lock(tenant_id),
    do: Repo.one!(from t in Tenant, where: t.id == ^tenant_id, lock: "FOR UPDATE")

  @doc "`:ok` with room for one more `schema`, else `cs` with `message` (`%{max}`) on `field`."
  @spec check(Tenant.t(), atom(), module(), Changeset.t(), atom(), String.t()) ::
          :ok | {:error, Changeset.t()}
  def check(tenant, limit, schema, cs, field, message) do
    max = QPBX.Core.effective_limits(tenant)[limit]

    if is_nil(max) or
         Repo.aggregate(from(r in schema, where: r.tenant_id == ^tenant.id), :count) < max,
       do: :ok,
       else: {:error, Changeset.add_error(cs, field, message, max: max, validation: :plan_limit)}
  end

  @doc "Whether `check/6` refused it."
  @spec reached?(Changeset.t()) :: boolean()
  def reached?(%Changeset{errors: errors}),
    do: Enum.any?(errors, fn {_, {_, opts}} -> opts[:validation] == :plan_limit end)
end
