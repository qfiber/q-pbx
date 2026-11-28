defmodule QPBX.Core.Ivrs do
  @moduledoc """
  A tenant's IVR menus (`QPBX.Core.Ivr`), as many as the plan allows (`max_ivrs`). Changes
  announce `ConfigChanged` (kind `ivrs`) so call control uses them on the next call.
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, Ivr, Scope, Tenant}
  alias QPBX.Repo

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from i in Ivr, where: i.tenant_id == ^tid, order_by: i.name)
      end)

  def get!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do: Scope.run(scope, fn -> Repo.get_by!(Ivr, id: id, tenant_id: tid) end)

  def change(%Ivr{} = ivr \\ %Ivr{}, attrs \\ %{}), do: Ivr.changeset(ivr, attrs)

  def create(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    Scope.run(scope, fn ->
      tenant = Repo.one!(from t in Tenant, where: t.id == ^tid, lock: "FOR UPDATE")
      cs = Ivr.changeset(%Ivr{tenant_id: tid}, attrs)

      with :ok <- within_limit(tenant, cs), do: Changes.insert(cs, actor, "ivr.create")
    end)
    |> Changes.announce(tid, "ivrs")
  end

  def update(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %Ivr{tenant_id: tid} = ivr,
        attrs,
        actor
      ) do
    Scope.run(scope, fn -> ivr |> Ivr.changeset(attrs) |> Changes.update(actor, "ivr.update") end)
    |> Changes.announce(tid, "ivrs")
  end

  def delete(%Scope{kind: :tenant, tenant_id: tid} = scope, %Ivr{tenant_id: tid} = ivr, actor) do
    Scope.run(scope, fn ->
      Changes.delete(Ecto.Changeset.change(ivr), actor, "ivr.delete", %{name: ivr.name})
    end)
    |> Changes.announce(tid, "ivrs")
  end

  defp within_limit(tenant, cs) do
    case QPBX.Core.effective_limits(tenant)[:max_ivrs] do
      nil ->
        :ok

      max ->
        if Repo.aggregate(from(i in Ivr, where: i.tenant_id == ^tenant.id), :count) < max,
          do: :ok,
          else:
            {:error, Ecto.Changeset.add_error(cs, :name, "the plan allows %{max} IVRs", max: max)}
    end
  end
end
