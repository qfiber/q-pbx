defmodule QPBX.Core.RingGroups do
  @moduledoc """
  A tenant's ring groups (`QPBX.Core.RingGroup`). Members must be the tenant's extensions; a
  group's number must not be an extension's (nor an extension's a group's: `Dialable`).
  Changes announce `ConfigChanged` so call control uses them on the next call.
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, Dialable, Extension, RingGroup, Scope}
  alias QPBX.Repo

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from g in RingGroup, where: g.tenant_id == ^tid, order_by: g.name)
      end)

  def get!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do: Scope.run(scope, fn -> Repo.get_by!(RingGroup, id: id, tenant_id: tid) end)

  def change(%RingGroup{} = group \\ %RingGroup{}, attrs \\ %{}),
    do: RingGroup.changeset(group, attrs)

  def create(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor),
    do:
      save(
        scope,
        RingGroup.changeset(%RingGroup{tenant_id: tid}, attrs),
        actor,
        "ring_group.create"
      )

  def update(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %RingGroup{tenant_id: tid} = g,
        attrs,
        actor
      ),
      do: save(scope, RingGroup.changeset(g, attrs), actor, "ring_group.update")

  def delete(%Scope{kind: :tenant, tenant_id: tid} = scope, %RingGroup{tenant_id: tid} = g, actor) do
    Scope.run(scope, fn ->
      Changes.delete(Ecto.Changeset.change(g), actor, "ring_group.delete", %{name: g.name})
    end)
    |> Changes.announce(tid, "ring_groups")
  end

  defp save(%Scope{tenant_id: tid} = scope, cs, actor, action) do
    op = if cs.data.id, do: &Changes.update/3, else: &Changes.insert/3

    Scope.run(scope, fn ->
      cs
      |> own_members(tid)
      |> Dialable.free(tid, :number, :ring_group)
      |> op.(actor, action)
    end)
    |> Changes.announce(tid, "ring_groups")
  end

  # Every extension member is one of the tenant's.
  defp own_members(cs, tid) do
    ids =
      for m <- Ecto.Changeset.get_field(cs, :members) || [],
          m.type == "extension",
          m.extension_id,
          do: m.extension_id

    known =
      Repo.all(from e in Extension, where: e.tenant_id == ^tid and e.id in ^ids, select: e.id)

    if Enum.all?(ids, &(&1 in known)),
      do: cs,
      else:
        Ecto.Changeset.add_error(cs, :members, "has an extension that is not this organization's")
  end
end
