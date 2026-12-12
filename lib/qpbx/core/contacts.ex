defmodule QPBX.Core.Contacts do
  @moduledoc """
  The company phonebook (`QPBX.Core.Contact`). Changes announce `ConfigChanged` (kind
  `contacts`): call control names callers by it and dials its speed dials on the next call.
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, Contact, Scope}
  alias QPBX.Repo

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from c in Contact, where: c.tenant_id == ^tid, order_by: [c.name, c.id])
      end)

  def get!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do: Scope.run(scope, fn -> Repo.get_by!(Contact, id: id, tenant_id: tid) end)

  def change(%Contact{} = c \\ %Contact{}, attrs \\ %{}), do: Contact.changeset(c, attrs)

  def create(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    Scope.run(scope, fn ->
      %Contact{tenant_id: tid}
      |> Contact.changeset(attrs)
      |> Changes.insert(actor, "contact.create")
    end)
    |> Changes.announce(tid, "contacts")
  end

  def update(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %Contact{tenant_id: tid} = c,
        attrs,
        actor
      ) do
    Scope.run(scope, fn ->
      c |> Contact.changeset(attrs) |> Changes.update(actor, "contact.update")
    end)
    |> Changes.announce(tid, "contacts")
  end

  def delete(%Scope{kind: :tenant, tenant_id: tid} = scope, %Contact{tenant_id: tid} = c, actor) do
    Scope.run(scope, fn ->
      Changes.delete(Ecto.Changeset.change(c), actor, "contact.delete", %{name: c.name})
    end)
    |> Changes.announce(tid, "contacts")
  end

  @doc """
  For call control: `%{names: %{e164 => name}, speed_dials: %{short => main e164}}` (a number
  in two contacts names the older one).
  """
  def of(tid) do
    contacts = Repo.all(from c in Contact, where: c.tenant_id == ^tid, order_by: c.inserted_at)

    %{
      names:
        contacts
        |> Enum.flat_map(fn c -> Enum.map(c.numbers, &{&1, c.name}) end)
        |> Enum.reverse()
        |> Map.new(),
      speed_dials:
        for(%{speed_dial: sd, numbers: [main | _]} <- contacts, sd, into: %{}, do: {sd, main})
    }
  end
end
