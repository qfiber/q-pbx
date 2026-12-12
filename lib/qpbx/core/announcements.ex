defmodule QPBX.Core.Announcements do
  @moduledoc """
  A tenant's announcements (`QPBX.Core.Announcement`). Changes announce `ConfigChanged` (kind
  `announcements`) so call control uses them on the next call.
  """
  import Ecto.Query
  alias QPBX.Core.{Announcement, Changes, Scope}
  alias QPBX.Repo

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from a in Announcement, where: a.tenant_id == ^tid, order_by: a.name)
      end)

  def get!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do: Scope.run(scope, fn -> Repo.get_by!(Announcement, id: id, tenant_id: tid) end)

  def change(%Announcement{} = a \\ %Announcement{}, attrs \\ %{}),
    do: Announcement.changeset(a, attrs)

  def create(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    Scope.run(scope, fn ->
      %Announcement{tenant_id: tid}
      |> Announcement.changeset(attrs)
      |> Changes.insert(actor, "announcement.create")
    end)
    |> Changes.announce(tid, "announcements")
  end

  def update(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %Announcement{tenant_id: tid} = a,
        attrs,
        actor
      ) do
    Scope.run(scope, fn ->
      a |> Announcement.changeset(attrs) |> Changes.update(actor, "announcement.update")
    end)
    |> Changes.announce(tid, "announcements")
  end

  def delete(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %Announcement{tenant_id: tid} = a,
        actor
      ) do
    Scope.run(scope, fn ->
      Changes.delete(Ecto.Changeset.change(a), actor, "announcement.delete", %{name: a.name})
    end)
    |> Changes.announce(tid, "announcements")
  end
end
