defmodule QPBX.Core.Owned do
  @moduledoc """
  Whether a record a tenant points at is that tenant's own: the one check for every id typed
  into a form or an API request (a destination, a number, a fax box, a rule's target).
  """
  import Ecto.Query
  alias QPBX.Core.Extension
  alias QPBX.Repo

  @doc "True when `id` (any form; a bad one is false) is a row of `schema` owned by tenant `tid`."
  def owned?(schema, tid, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.exists?(from r in schema, where: r.id == ^id and r.tenant_id == ^tid)
      :error -> false
    end
  end

  @doc "Adds `message` to `field` when the changeset's id there is set and not tenant `tid`'s."
  def validate(cs, field, schema, tid, message \\ "is not this organization's") do
    id = Ecto.Changeset.get_field(cs, field)

    if is_nil(id) or owned?(schema, tid, id),
      do: cs,
      else: Ecto.Changeset.add_error(cs, field, message)
  end

  @doc "Adds an error to `field` (a group's members) unless every one of `ids` is an extension of tenant `tid`."
  def extensions(cs, field, ids, tid) do
    known =
      Repo.all(from e in Extension, where: e.tenant_id == ^tid and e.id in ^ids, select: e.id)

    if ids -- known == [],
      do: cs,
      else:
        Ecto.Changeset.add_error(cs, field, "has an extension that is not this organization's")
  end
end
