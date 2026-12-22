defmodule QPBX.Core.Resellers do
  @moduledoc """
  Resellers, kept by the platform (`docs/RESELLERS.md`, R-1): made, changed and deleted by
  platform admins (audited); a company is put under one with its `reseller_id`. A reseller's
  company keeps to the plans the reseller may use: a company is refused a plan the reseller does
  not have, and a plan cannot be taken from a reseller while one of its companies is on it. A
  reseller with companies cannot be deleted.
  """
  import Ecto.Query
  import Ecto.Changeset
  alias Ecto.Multi
  alias QPBX.Core.{Audit, Plan, Reseller, Tenant}
  alias QPBX.Repo

  @doc "Every reseller with its number of companies, by name: `[{reseller, count}]`."
  def list do
    Repo.all(
      from r in Reseller,
        left_join: t in Tenant,
        on: t.reseller_id == r.id,
        group_by: r.id,
        order_by: r.name,
        select: {r, count(t.id)}
    )
  end

  def get!(id), do: Repo.get!(Reseller, id)

  @doc "A reseller's companies, by name, with their plans."
  def tenants(%Reseller{id: id}),
    do: Repo.all(from t in Tenant, where: t.reseller_id == ^id, order_by: t.name, preload: :plan)

  def change(%Reseller{} = r \\ %Reseller{}, attrs \\ %{}), do: Reseller.changeset(r, attrs)

  def create(attrs, actor),
    do:
      save(
        :insert,
        %Reseller{} |> Reseller.changeset(attrs) |> plans_exist(),
        "reseller.create",
        actor
      )

  def update(%Reseller{} = r, attrs, actor) do
    cs = r |> Reseller.changeset(attrs) |> plans_exist() |> plans_in_use()
    save(:update, cs, "reseller.update", actor)
  end

  @doc "Deletes a reseller: `{:error, :has_tenants}` while it has companies."
  def delete(%Reseller{} = r, actor) do
    if Repo.exists?(from t in Tenant, where: t.reseller_id == ^r.id) do
      {:error, :has_tenants}
    else
      Multi.new()
      |> Multi.insert(
        :audit,
        Audit.entry(actor, "reseller.delete", r, %{name: r.name, slug: r.slug})
      )
      |> Multi.delete(:record, r)
      |> Audit.commit(:record)
    end
  end

  @doc """
  For a company's changeset: when it is (or goes) under a reseller, its plan is one the
  reseller may use.
  """
  def validate_tenant(cs) do
    with rid when is_binary(rid) <- get_field(cs, :reseller_id),
         pid when is_binary(pid) <- get_field(cs, :plan_id),
         true <- changed?(cs, :reseller_id) or changed?(cs, :plan_id),
         %Reseller{plan_ids: ids} <- Repo.get(Reseller, rid),
         false <- pid in ids do
      add_error(cs, :plan_id, "is not one of the reseller's plans")
    else
      _ -> cs
    end
  end

  defp plans_exist(cs) do
    validate_change(cs, :plan_ids, fn :plan_ids, ids ->
      found = Repo.aggregate(from(p in Plan, where: p.id in ^ids), :count)
      if found == length(ids), do: [], else: [plan_ids: "has an invalid entry"]
    end)
  end

  defp plans_in_use(%{data: %{id: id}} = cs) do
    validate_change(cs, :plan_ids, fn :plan_ids, ids ->
      if Repo.exists?(from t in Tenant, where: t.reseller_id == ^id and t.plan_id not in ^ids),
        do: [plan_ids: "one of its organizations is on a plan you took away"],
        else: []
    end)
  end

  defp save(op, cs, action, actor) do
    Multi.new()
    |> then(&apply(Multi, op, [&1, :record, cs]))
    |> Audit.add(actor, action, :record, cs)
    |> Audit.commit(:record)
  end
end
