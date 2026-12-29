defmodule QPBX.Core.Dids do
  @moduledoc """
  Phone numbers. The platform adds them on a carrier trunk and assigns them to tenants; a
  tenant points its numbers at destinations. A backup number belongs to the same tenant as its
  main number and routes like it. The platform may give a number to a reseller (its pool), who
  gives it to its companies; a company's number is always in its reseller's pool.
  """
  import Ecto.Query

  alias QPBX.Core.{
    Changes,
    Did,
    Reseller,
    Resellers,
    ResellerTenants,
    Reservations,
    Scope,
    Tenant,
    Trunk
  }

  alias QPBX.Repo

  def list(%Scope{kind: :platform}), do: Repo.all(from d in Did, order_by: d.number)

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from d in Did, where: d.tenant_id == ^tid, order_by: d.number)
      end)

  def list(%Scope{kind: :reseller, reseller_id: rid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from d in Did, where: d.reseller_id == ^rid, order_by: d.number)
      end)

  def get!(%Scope{kind: :platform}, id), do: Repo.get!(Did, id)

  def get!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do:
      Scope.run(scope, fn ->
        Repo.one!(from d in Did, where: d.id == ^id and d.tenant_id == ^tid)
      end)

  def get!(%Scope{kind: :reseller, reseller_id: rid} = scope, id),
    do:
      Scope.run(scope, fn ->
        Repo.one!(from d in Did, where: d.id == ^id and d.reseller_id == ^rid)
      end)

  def change(%Did{} = did \\ %Did{}, attrs \\ %{}), do: Did.platform_changeset(did, attrs)
  def change_destination(%Did{} = did, attrs \\ %{}), do: Did.destination_changeset(did, attrs)

  ## Platform

  def create(%Scope{kind: :platform} = scope, attrs, actor) do
    Reservations.write(fn -> %Did{} |> checked(attrs) |> refers() end, actor, fn ->
      Scope.run(scope, fn -> %Did{} |> checked(attrs) |> Changes.insert(actor, "did.create") end)
    end)
    |> announce()
  end

  defp checked(did, attrs),
    do: did |> Did.platform_changeset(attrs) |> check_alias() |> check_reseller()

  defp refers(cs),
    do: Reservations.refers(cs, trunk_id: Trunk, tenant_id: Tenant, reseller_id: Reseller)

  @doc "Moving a number to another tenant (or none) clears its destination and hold music; its backup numbers move with it. Taken from a company it stays in the reseller's pool, unless `reseller_id` is given."
  def update(%Scope{kind: :platform} = scope, %Did{} = did, attrs, actor) do
    Reservations.write(fn -> did |> checked(attrs) |> refers() end, actor, fn ->
      Scope.run(scope, fn -> save(did, attrs, actor) end)
    end)
    |> announce(did.tenant_id)
  end

  defp save(%Did{tenant_id: old_tenant} = did, attrs, actor) do
    cs = checked(did, attrs)

    cs =
      if Ecto.Changeset.get_change(cs, :tenant_id, old_tenant) != old_tenant,
        do: clear_destination(cs),
        else: cs

    with {:ok, did} <- Changes.update(cs, actor, "did.update") do
      Repo.update_all(from(a in Did, where: a.alias_of_id == ^did.id),
        set: [tenant_id: did.tenant_id, reseller_id: did.reseller_id]
      )

      {:ok, did}
    end
  end

  def delete(%Scope{kind: :platform} = scope, %Did{id: id} = did, actor) do
    # Its backup numbers go with it.
    gone = fn -> Repo.all(from d in Did, where: d.id == ^id or d.alias_of_id == ^id) end

    Reservations.delete(gone, fn ->
      Scope.run(scope, fn -> Changes.delete(did, actor, "did.delete", %{number: did.number}) end)
    end)
    |> announce()
  end

  ## Reseller

  @doc "Gives a number of the reseller's pool to one of its companies, or takes it back (nil)."
  def assign(%Scope{kind: :reseller} = scope, id, tenant_id, actor) do
    did = get!(scope, id)
    tenant = tenant_id && ResellerTenants.get!(scope, tenant_id)

    if did.alias_of_id,
      do: {:error, :backup_number},
      else: update(%Scope{kind: :platform}, did, %{tenant_id: tenant && tenant.id}, actor)
  end

  @doc "A company under another reseller (or none) takes its numbers along."
  def follow_tenant(%Tenant{reseller_id: rid} = saved, %Tenant{reseller_id: rid}), do: saved

  def follow_tenant(%Tenant{id: tid, reseller_id: rid} = saved, _before) do
    Repo.update_all(from(d in Did, where: d.tenant_id == ^tid), set: [reseller_id: rid])
    saved
  end

  ## Tenant

  def set_destination(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %Did{tenant_id: tid, alias_of_id: nil} = did,
        attrs,
        actor
      ) do
    Scope.run(scope, fn ->
      did |> Did.destination_changeset(attrs) |> Changes.update(actor, "did.destination")
    end)
    |> announce()
  end

  def set_destination(%Scope{kind: :tenant}, %Did{alias_of_id: id}, _attrs, _actor)
      when not is_nil(id),
      do: {:error, :backup_number}

  # A backup number points at a main number of the same tenant, which is not itself a backup.
  defp check_alias(cs) do
    case Ecto.Changeset.get_field(cs, :alias_of_id) do
      nil ->
        cs

      main_id ->
        case Repo.get(Did, main_id) do
          %Did{alias_of_id: nil} = main when main_id != cs.data.id ->
            cs
            |> Ecto.Changeset.change(tenant_id: main.tenant_id, reseller_id: main.reseller_id)
            |> clear_destination()

          _ ->
            Ecto.Changeset.add_error(cs, :alias_of_id, "must be a main number")
        end
    end
  end

  # With a company, its reseller's pool; a pool has room for it and its backup numbers.
  defp check_reseller(cs) do
    given = Ecto.Changeset.get_change(cs, :reseller_id)

    cs =
      case Ecto.Changeset.get_field(cs, :tenant_id) do
        nil -> cs
        tid -> Ecto.Changeset.change(cs, reseller_id: reseller_of(tid))
      end

    if given && given != Ecto.Changeset.get_field(cs, :reseller_id),
      do: Ecto.Changeset.add_error(cs, :reseller_id, "is not the reseller of its organization"),
      else: check_room(cs, Ecto.Changeset.get_change(cs, :reseller_id))
  end

  defp reseller_of(tid),
    do: Repo.one(from t in Tenant, where: t.id == ^tid, select: t.reseller_id)

  defp check_room(cs, nil), do: cs

  defp check_room(%{data: did} = cs, rid) do
    moving = 1 + count(from d in Did, where: d.alias_of_id == ^(did.id || rid))

    with %Reseller{max_numbers: max} = r when is_integer(max) <- Resellers.lock(rid),
         here = count(from d in Did, where: d.reseller_id == ^rid),
         true <- here + r.elsewhere_numbers + moving > max do
      Ecto.Changeset.add_error(
        cs,
        :reseller_id,
        "the reseller's limit of %{max} numbers is reached",
        max: max
      )
    else
      _ -> cs
    end
  end

  defp count(q), do: Repo.aggregate(q, :count)

  defp clear_destination(cs),
    do:
      Ecto.Changeset.change(cs,
        destination_type: nil,
        destination_id: nil,
        destination_number: nil,
        hold_prompt_id: nil
      )

  defp announce(result, also_tenant \\ nil)

  defp announce({:ok, did} = ok, also_tenant) do
    for tid <- Enum.uniq([did.tenant_id, also_tenant]), do: Changes.announce(ok, tid, "dids")
    ok
  end

  defp announce(other, _), do: other
end
