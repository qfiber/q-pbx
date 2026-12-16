defmodule QPBX.Core.DestinationClasses do
  @moduledoc """
  The platform's list of destination classes (`QPBX.Core.DestinationClass`). One in use (by a
  prefix, a route, a plan, or for numbers matching no prefix) cannot be deleted.
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, DestinationClass, Plan, Scope, Tenant}
  alias QPBX.Repo

  @doc "Every class, cheap to costly."
  def list, do: Repo.all(from c in DestinationClass, order_by: [c.position, c.key])
  def keys, do: Enum.map(list(), & &1.key)
  def get!(id), do: Repo.get!(DestinationClass, id)

  def change(%DestinationClass{} = class \\ %DestinationClass{}, attrs \\ %{}),
    do: DestinationClass.changeset(class, attrs)

  def create(%Scope{kind: :platform} = scope, attrs, actor),
    do: save(scope, change(%DestinationClass{}, attrs), actor, "destination_class.create")

  def update(%Scope{kind: :platform} = scope, %DestinationClass{} = class, attrs, actor),
    do: save(scope, change(class, attrs), actor, "destination_class.update")

  defp save(scope, cs, actor, action) do
    Scope.run(scope, fn ->
      # One class each: choosing this one takes it from the other.
      for field <- [:home, :abroad], cs.valid?, Ecto.Changeset.get_change(cs, field) do
        Repo.update_all(from(c in DestinationClass, where: field(c, ^field)),
          set: [{field, false}]
        )
      end

      Changes.save(cs, actor, action)
    end)
    |> announce()
  end

  def delete(%Scope{kind: :platform} = scope, %DestinationClass{} = class, actor) do
    Scope.run(scope, fn ->
      in_plan? =
        Repo.exists?(from p in Plan, where: ^class.key in p.allowed_destination_classes)

      cs =
        class
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.foreign_key_constraint(:key,
          name: :number_classes_class_fkey,
          message: "is in use"
        )
        |> Ecto.Changeset.foreign_key_constraint(:key,
          name: :outbound_routes_destination_class_fkey,
          message: "is in use"
        )

      if in_plan? or class.home or class.abroad,
        do: {:error, Ecto.Changeset.add_error(cs, :key, "is in use")},
        else: remove(cs, actor)
    end)
    |> announce()
  end

  defp remove(cs, actor) do
    with {:ok, class} <- Changes.delete(cs, actor, "destination_class.delete") do
      forget_limits(class.key)
      {:ok, class}
    end
  end

  # Minute caps of a class that is gone would fail the next save of their plan or company.
  defp forget_limits(key) do
    limits = for p <- Plan.periods(), do: Plan.class_minutes_limit(key, p)

    Repo.update_all(
      from(p in Plan,
        update: [set: [class_minutes: fragment("? - ?::text[]", p.class_minutes, ^limits)]]
      ),
      []
    )

    Repo.update_all(
      from(t in Tenant,
        update: [set: [limit_overrides: fragment("? - ?::text[]", t.limit_overrides, ^limits)]]
      ),
      []
    )
  end

  # Plans name the classes: every company's limits are read again too.
  defp announce(result),
    do: result |> Changes.announce(nil, "number_classes") |> Changes.announce(nil, "plans")
end
