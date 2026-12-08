defmodule QPBX.Core.Queues do
  @moduledoc """
  A tenant's call queues (`QPBX.Core.Queue`), as many as the plan allows (`max_queues`). Agents
  must be the tenant's extensions; a queue's number shares the tenant's short numbers
  (`Dialable`). Changes announce `ConfigChanged` (kind `queues`) so call control uses them on
  the next call.
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, Dialable, Extension, Queue, Scope, Tenant}
  alias QPBX.Repo

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from q in Queue, where: q.tenant_id == ^tid, order_by: q.name)
      end)

  def get!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do: Scope.run(scope, fn -> Repo.get_by!(Queue, id: id, tenant_id: tid) end)

  def change(%Queue{} = queue \\ %Queue{}, attrs \\ %{}), do: Queue.changeset(queue, attrs)

  def create(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    Scope.run(scope, fn ->
      tenant = Repo.one!(from t in Tenant, where: t.id == ^tid, lock: "FOR UPDATE")
      cs = %Queue{tenant_id: tid} |> Queue.changeset(attrs) |> checked(tid)

      with :ok <- within_limit(tenant, cs),
           do: Changes.insert(cs, actor, "queue.create")
    end)
    |> Changes.announce(tid, "queues")
  end

  def update(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %Queue{tenant_id: tid} = q,
        attrs,
        actor
      ) do
    Scope.run(scope, fn ->
      q |> Queue.changeset(attrs) |> checked(tid) |> Changes.update(actor, "queue.update")
    end)
    |> Changes.announce(tid, "queues")
  end

  def delete(%Scope{kind: :tenant, tenant_id: tid} = scope, %Queue{tenant_id: tid} = q, actor) do
    Scope.run(scope, fn ->
      Changes.delete(Ecto.Changeset.change(q), actor, "queue.delete", %{name: q.name})
    end)
    |> Changes.announce(tid, "queues")
  end

  defp checked(cs, tid), do: cs |> own_members(tid) |> Dialable.free(tid, :number, :queue)

  # Every agent is one of the tenant's extensions.
  defp own_members(cs, tid) do
    ids =
      for m <- Ecto.Changeset.get_field(cs, :members) || [], m.extension_id, do: m.extension_id

    known =
      Repo.all(from e in Extension, where: e.tenant_id == ^tid and e.id in ^ids, select: e.id)

    if Enum.all?(ids, &(&1 in known)),
      do: cs,
      else:
        Ecto.Changeset.add_error(cs, :members, "has an extension that is not this organization's")
  end

  defp within_limit(tenant, cs) do
    case QPBX.Core.effective_limits(tenant)[:max_queues] do
      nil ->
        :ok

      max ->
        if Repo.aggregate(from(q in Queue, where: q.tenant_id == ^tenant.id), :count) < max,
          do: :ok,
          else:
            {:error,
             Ecto.Changeset.add_error(cs, :name, "the plan allows %{max} queues", max: max)}
    end
  end
end
