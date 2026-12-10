defmodule QPBX.Core.FaxBoxes do
  @moduledoc """
  A tenant's fax boxes (`QPBX.Core.FaxBox`). The users who see a box must be the tenant's.
  Changes announce `ConfigChanged` (kind `fax_boxes`) so call control uses them on the next call.
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, Did, Extension, FaxBox, Scope, User}
  alias QPBX.Repo

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from b in FaxBox, where: b.tenant_id == ^tid, order_by: b.name)
      end)

  def get!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do: Scope.run(scope, fn -> Repo.get_by!(FaxBox, id: id, tenant_id: tid) end)

  @doc false
  # For the fax job (no scope: a background job), by id within a tenant.
  def of(tid, id), do: Repo.one(from b in FaxBox, where: b.id == ^id and b.tenant_id == ^tid)

  def change(%FaxBox{} = box \\ %FaxBox{}, attrs \\ %{}), do: FaxBox.changeset(box, attrs)

  def create(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor),
    do: save(scope, FaxBox.changeset(%FaxBox{tenant_id: tid}, attrs), actor, "fax_box.create")

  def update(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %FaxBox{tenant_id: tid} = b,
        attrs,
        actor
      ),
      do: save(scope, FaxBox.changeset(b, attrs), actor, "fax_box.update")

  def delete(%Scope{kind: :tenant, tenant_id: tid} = scope, %FaxBox{tenant_id: tid} = b, actor) do
    Scope.run(scope, fn ->
      Changes.delete(Ecto.Changeset.change(b), actor, "fax_box.delete", %{name: b.name})
    end)
    |> Changes.announce(tid, "fax_boxes")
  end

  defp save(%Scope{tenant_id: tid} = scope, cs, actor, action) do
    op = if cs.data.id, do: &Changes.update/3, else: &Changes.insert/3

    Scope.run(scope, fn -> cs |> own_users(tid) |> op.(actor, action) end)
    |> Changes.announce(tid, "fax_boxes")
  end

  defp own_users(cs, tid) do
    ids = Ecto.Changeset.get_field(cs, :user_ids) || []
    known = Repo.all(from u in User, where: u.tenant_id == ^tid and u.id in ^ids, select: u.id)

    if length(known) == length(ids),
      do: cs,
      else: Ecto.Changeset.add_error(cs, :user_ids, "has a user that is not this organization's")
  end

  @doc """
  The number a box's faxes are sent from: the first one pointed at the box, else the first one
  that reaches it through a fax or mixed extension, else nil.
  """
  def number(%Scope{kind: :tenant, tenant_id: tid} = scope, box_id) do
    Scope.run(scope, fn ->
      Repo.one(
        from d in Did,
          left_join: e in Extension,
          on:
            d.destination_type == "extension" and e.id == d.destination_id and
              e.tenant_id == ^tid and e.call_type in ["fax", "mixed"],
          where: d.tenant_id == ^tid,
          where:
            (d.destination_type == "fax_box" and d.destination_id == ^box_id) or
              e.fax_box_id == ^box_id,
          order_by: [desc: d.destination_type == "fax_box", asc: d.number],
          limit: 1,
          select: d.number
      )
    end)
  end

  @doc "The boxes a tenant user sees (all of them for an admin)."
  def visible(%Scope{kind: :tenant, tenant_id: tid} = scope, %User{} = user) do
    Scope.run(scope, fn ->
      q = from b in FaxBox, where: b.tenant_id == ^tid, order_by: b.name

      if User.role(user) == "tenant_admin",
        do: Repo.all(q),
        else: Repo.all(from b in q, where: ^user.id in b.user_ids)
    end)
  end
end
