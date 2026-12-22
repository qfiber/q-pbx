defmodule QPBX.Core.ResellerTenants do
  @moduledoc """
  A reseller's own companies (`docs/RESELLERS.md`, R-2), read in its scope (row-level security
  hides everyone else's) and changed only after being read there: created and changed within its
  plans and limits, limit overrides only below the plan's.
  """
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Core.{AuditLog, Plan, Reseller, ResellerAdmin, Scope, Tenant, User}
  alias QPBX.Repo

  @fields ~w(name plan_id timezone locale voice_language date_format clock limit_overrides)

  def list(%Scope{kind: :reseller, reseller_id: rid} = scope) do
    Scope.run(scope, fn ->
      Repo.all(
        from t in Tenant,
          where: t.reseller_id == ^rid,
          order_by: t.name,
          preload: [:plan, :reseller]
      )
    end)
  end

  @doc "One of its companies; raises for anyone else's."
  def get!(%Scope{kind: :reseller, reseller_id: rid} = scope, id) do
    Scope.run(scope, fn ->
      Repo.one!(
        from t in Tenant,
          where: t.id == ^id and t.reseller_id == ^rid,
          preload: [:plan, :reseller]
      )
    end)
  end

  @doc "The reseller admin working inside one of its companies, as that company's admin; `:error` for any other's."
  def act_in(%ResellerAdmin{reseller_id: rid} = admin, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Tenant{} = t <- Repo.get_by(Tenant, id: id, reseller_id: rid) do
      {:ok, %{admin | tenant: t, tenant_id: t.id}}
    else
      _ -> :error
    end
  end

  @doc "Names of resellers by id (a company's audit log)."
  def reseller_names(ids),
    do: Map.new(Repo.all(from r in Reseller, where: r.id in ^ids, select: {r.id, r.name}))

  @doc "The plans it may give its companies."
  def plans(%Scope{kind: :reseller, reseller_id: rid} = scope) do
    Scope.run(scope, fn ->
      ids = Repo.get!(Reseller, rid).plan_ids
      Repo.all(from p in Plan, where: p.id in ^ids, order_by: p.name)
    end)
  end

  def create(%Scope{kind: :reseller, reseller_id: rid}, attrs, admin_attrs, actor) do
    attrs
    |> Map.take(["slug" | @fields -- ["limit_overrides"]])
    |> Map.put("reseller_id", rid)
    |> Core.create_tenant_with_admin(admin_attrs, actor)
  end

  def update(%Scope{kind: :reseller} = scope, id, attrs, actor) do
    tenant = get!(scope, id)
    attrs = Map.take(attrs, @fields)
    cs = Core.change_tenant(tenant, attrs)

    if lowers?(tenant, cs),
      do: Core.update_tenant(tenant, attrs, actor),
      else:
        {:error,
         Ecto.Changeset.add_error(cs, :limit_overrides, "can only be below the plan's limits")}
  end

  # What the platform allowed above the plan may stay, on the same plan.
  defp lowers?(tenant, cs) do
    new = Ecto.Changeset.get_field(cs, :limit_overrides) || %{}
    kept = if Ecto.Changeset.changed?(cs, :plan_id), do: %{}, else: tenant.limit_overrides || %{}

    case Repo.get(Plan, Ecto.Changeset.get_field(cs, :plan_id)) do
      nil ->
        true

      plan ->
        max =
          Map.new(Core.effective_limits(%{tenant | plan: plan, limit_overrides: %{}}), fn {k, v} ->
            {to_string(k), v}
          end)

        Enum.all?(new, fn {k, v} ->
          Map.fetch(kept, k) == {:ok, v} or is_nil(max[k]) or (is_integer(v) and v <= max[k])
        end)
    end
  end

  @doc "The audit entries of the reseller and its companies, newest first."
  def audit_logs(%Scope{kind: :reseller, reseller_id: rid} = scope, limit \\ 300) do
    Scope.run(scope, fn ->
      Repo.all(
        from a in AuditLog,
          where: a.reseller_id == ^rid,
          order_by: [desc: a.inserted_at, desc: a.id],
          limit: ^limit
      )
    end)
  end

  @doc "Emails of its admins and its companies' users among `ids`, by id."
  def account_emails(%Scope{kind: :reseller, reseller_id: rid}, ids) do
    ids = ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    users =
      from u in User,
        join: t in Tenant,
        on: t.id == u.tenant_id,
        where: u.id in ^ids and t.reseller_id == ^rid,
        select: {u.id, u.email}

    admins =
      from a in ResellerAdmin,
        where: a.id in ^ids and a.reseller_id == ^rid,
        select: {a.id, a.email}

    Map.new(Repo.all(users) ++ Repo.all(admins))
  end
end
