defmodule QPBX.Core.Resellers do
  @moduledoc """
  Resellers, kept by the platform (`docs/RESELLERS.md`, R-1): made, changed and deleted by
  platform admins (audited); a company is put under one with its `reseller_id`. A reseller's
  company keeps to the plans the reseller may use: a company is refused a plan the reseller does
  not have, and a plan cannot be taken from a reseller while one of its companies is on it. Its
  limits hold over all its companies, in a directory's other cells too (`QPBX.Core.ResellerUse`),
  whoever makes the change (companies here, extensions in `Extensions.create/3`, numbers in `Dids`, calls in
  `Telephony.Admission`). A reseller with companies cannot be
  deleted. In a cell of a directory only the directory makes and changes them (`QPBX.Core.SharedResellers`).
  """
  import Ecto.Query
  import Ecto.Changeset
  alias Ecto.Multi
  alias QPBX.Core.{Audit, Extension, Plan, Reseller, Reservations, SharedSettings, Suspension}
  alias QPBX.Core.Tenant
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

  def create(attrs, actor) do
    cs =
      %Reseller{}
      |> Reseller.changeset(attrs)
      |> plans_exist()
      |> Reservations.with_id(Ecto.UUID.generate())

    checked = fn -> unsafe_validate_unique(cs, :name, Repo) end

    with :ok <- SharedSettings.changeable() do
      Reservations.write(checked, actor, fn -> save(:insert, cs, "reseller.create", actor) end)
    end
  end

  def update(%Reseller{} = r, attrs, actor) do
    cs = r |> Reseller.changeset(attrs) |> plans_exist() |> plans_in_use()

    with :ok <- SharedSettings.changeable(r),
         {:ok, saved} <- save(:update, cs, "reseller.update", actor) do
      # Call control keeps the calls limit with each company.
      if saved.max_concurrent_calls != r.max_concurrent_calls, do: Suspension.follow(saved)
      {:ok, saved}
    end
  end

  @doc "Deletes a reseller: `{:error, :has_tenants}` while it has companies."
  def delete(%Reseller{} = r, actor) do
    with :ok <- SharedSettings.changeable(r) do
      if Repo.exists?(from t in Tenant, where: t.reseller_id == ^r.id),
        do: {:error, :has_tenants},
        else: remove(r, actor)
    end
  end

  @doc false
  def remove(%Reseller{} = r, actor) do
    Reservations.delete({:organization, r.id}, fn ->
      Multi.new()
      |> Multi.insert(
        :audit,
        Audit.entry(actor, "reseller.delete", r, %{name: r.name, slug: r.slug})
      )
      |> Multi.delete(:record, r)
      |> Audit.commit(:record)
    end)
  end

  @doc "The reseller, its row held until the transaction ends: its limits checked one change at a time."
  def lock(id), do: Repo.one(from r in Reseller, where: r.id == ^id, lock: "FOR UPDATE")

  @doc "The limit of calls at once of each of these, by id, their rows held until the transaction ends."
  def lock_limits(ids) do
    Repo.all(
      from r in Reseller,
        where: r.id in ^ids,
        order_by: r.id,
        lock: "FOR UPDATE",
        select: {r.id, r.max_concurrent_calls}
    )
  end

  defp count_extensions(id) do
    Repo.aggregate(
      from(e in Extension,
        join: t in Tenant,
        on: t.id == e.tenant_id,
        where: t.reseller_id == ^id
      ),
      :count
    )
  end

  @doc """
  Runs `fun` with whether the company's reseller has room for another extension (true without a
  reseller or limit), holding the reseller's row so parallel requests cannot pass the limit.
  Outside a tenant scope only: inside one the other companies' extensions are hidden.
  """
  def with_extension_room(tenant_id, fun) do
    limited =
      from r in Reseller,
        join: t in Tenant,
        on: t.reseller_id == r.id,
        where: t.id == ^tenant_id and not is_nil(r.max_extensions)

    if Repo.exists?(limited) do
      Repo.transaction(fn ->
        r = Repo.one!(from r in limited, lock: fragment("FOR UPDATE OF ?", r))

        (count_extensions(r.id) + r.elsewhere_extensions < r.max_extensions)
        |> fun.()
        |> or_rollback()
      end)
    else
      fun.(true)
    end
  end

  defp or_rollback({:ok, result}), do: result
  defp or_rollback({:error, reason}), do: Repo.rollback(reason)

  @doc """
  A company's reseller and its limit of calls at once, `%{id, max_calls, share}` (nil: none, still counted for a limit set
  later), or nil without one. `share`: this cell's part of it (`QPBX.Directory.CallShares`), nil: the whole.
  """
  def call_limit(%Tenant{reseller_id: nil}), do: nil

  def call_limit(%Tenant{reseller_id: id}) do
    with %Reseller{max_concurrent_calls: max, calls_share: share} <- Repo.get(Reseller, id),
         do: %{id: id, max_calls: max, share: share}
  end

  @doc """
  For a company's changeset: when it is (or goes) under a reseller, its plan is one the
  reseller may use, and the reseller has room for it.
  """
  def validate_tenant(cs), do: cs |> validate_plan() |> validate_room()

  defp validate_room(cs) do
    with rid when is_binary(rid) <- get_change(cs, :reseller_id),
         %Reseller{} = r <- lock(rid) do
      cs |> room_for_company(r) |> room_for_extensions(r)
    else
      _ -> cs
    end
  end

  defp room_for_company(cs, %{max_tenants: nil}), do: cs

  defp room_for_company(cs, %{max_tenants: max} = r) do
    here = Repo.aggregate(from(t in Tenant, where: t.reseller_id == ^r.id), :count)

    if here + r.elsewhere_tenants >= max,
      do:
        add_error(cs, :name, "the reseller's limit of %{max} organizations is reached", max: max),
      else: cs
  end

  # A company moved under it brings its extensions.
  defp room_for_extensions(%{data: %{id: id}} = cs, %{max_extensions: max} = r)
       when is_binary(id) and is_integer(max) do
    brings = Repo.aggregate(from(e in Extension, where: e.tenant_id == ^id), :count)

    if brings > 0 and count_extensions(r.id) + r.elsewhere_extensions + brings > max,
      do: add_error(cs, :name, "the reseller's limit of %{max} extensions is reached", max: max),
      else: cs
  end

  defp room_for_extensions(cs, _r), do: cs

  defp validate_plan(cs) do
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

  @doc false
  def plans_exist(cs) do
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
