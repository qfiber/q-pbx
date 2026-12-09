defmodule QPBX.Core.PagingGroups do
  @moduledoc """
  A tenant's paging groups (`QPBX.Core.PagingGroup`). Their extensions must be the tenant's; a
  group's number shares the tenant's short numbers (`Dialable`). Changes announce
  `ConfigChanged` (kind `paging_groups`) so call control uses them on the next call.
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, Dialable, Owned, PagingGroup, Scope}
  alias QPBX.Repo

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from g in PagingGroup, where: g.tenant_id == ^tid, order_by: g.name)
      end)

  def get!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do: Scope.run(scope, fn -> Repo.get_by!(PagingGroup, id: id, tenant_id: tid) end)

  def change(%PagingGroup{} = group \\ %PagingGroup{}, attrs \\ %{}),
    do: PagingGroup.changeset(group, attrs)

  def create(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor),
    do: save(scope, %PagingGroup{tenant_id: tid}, attrs, &Changes.insert/3, actor, "create")

  def update(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %PagingGroup{tenant_id: tid} = g,
        attrs,
        actor
      ),
      do: save(scope, g, attrs, &Changes.update/3, actor, "update")

  def delete(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %PagingGroup{tenant_id: tid} = g,
        actor
      ) do
    Scope.run(scope, fn ->
      Changes.delete(Ecto.Changeset.change(g), actor, "paging_group.delete", %{name: g.name})
    end)
    |> Changes.announce(tid, "paging_groups")
  end

  defp save(%Scope{tenant_id: tid} = scope, group, attrs, op, actor, action) do
    Scope.run(scope, fn ->
      cs = PagingGroup.changeset(group, attrs)

      # Only a changed list: one saved earlier may hold an extension deleted since.
      cs
      |> Owned.extensions(:extension_ids, Ecto.Changeset.get_change(cs, :extension_ids, []), tid)
      |> Dialable.free(tid, :number, :paging_group)
      |> op.(actor, "paging_group." <> action)
    end)
    |> Changes.announce(tid, "paging_groups")
  end
end
