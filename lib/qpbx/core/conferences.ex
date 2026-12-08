defmodule QPBX.Core.Conferences do
  @moduledoc """
  A tenant's conference rooms (`QPBX.Core.Conference`), as many as the plan allows
  (`max_conferences`). A room's number shares the tenant's short numbers (`Dialable`). Changes
  announce `ConfigChanged` (kind `conferences`) so call control uses them on the next call.
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, Conference, Dialable, Scope, Tenant}
  alias QPBX.Repo

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from c in Conference, where: c.tenant_id == ^tid, order_by: c.name)
      end)

  def get!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do: Scope.run(scope, fn -> Repo.get_by!(Conference, id: id, tenant_id: tid) end)

  @doc "A room by id, any tenant's, or nil (call control: a room's live events)."
  def get_any(id), do: Repo.get(Conference, id)

  def change(%Conference{} = room \\ %Conference{}, attrs \\ %{}),
    do: Conference.changeset(room, attrs)

  def create(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    Scope.run(scope, fn ->
      tenant = Repo.one!(from t in Tenant, where: t.id == ^tid, lock: "FOR UPDATE")
      cs = %Conference{tenant_id: tid} |> Conference.changeset(attrs) |> free(tid)

      with :ok <- within_limit(tenant, cs),
           do: Changes.insert(cs, actor, "conference.create")
    end)
    |> Changes.announce(tid, "conferences")
  end

  def update(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %Conference{tenant_id: tid} = room,
        attrs,
        actor
      ) do
    Scope.run(scope, fn ->
      room
      |> Conference.changeset(attrs)
      |> free(tid)
      |> Changes.update(actor, "conference.update")
    end)
    |> Changes.announce(tid, "conferences")
  end

  def delete(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %Conference{tenant_id: tid} = room,
        actor
      ) do
    Scope.run(scope, fn ->
      Changes.delete(Ecto.Changeset.change(room), actor, "conference.delete", %{name: room.name})
    end)
    |> Changes.announce(tid, "conferences")
  end

  defp free(cs, tid), do: Dialable.free(cs, tid, :number, :conference)

  defp within_limit(tenant, cs) do
    case QPBX.Core.effective_limits(tenant)[:max_conferences] do
      nil ->
        :ok

      max ->
        if Repo.aggregate(from(c in Conference, where: c.tenant_id == ^tenant.id), :count) < max,
          do: :ok,
          else:
            {:error,
             Ecto.Changeset.add_error(cs, :name, "the plan allows %{max} conference rooms",
               max: max
             )}
    end
  end
end
