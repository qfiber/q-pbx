defmodule QPBX.Core.TimeConditions do
  @moduledoc """
  A tenant's time conditions (`QPBX.Core.TimeCondition`) and holidays (`QPBX.Core.Holiday`).
  Changes announce `ConfigChanged` (kind `time_conditions`) so call control uses them on the
  next call.
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, Holiday, Scope, TimeCondition}
  alias QPBX.Repo

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from c in TimeCondition, where: c.tenant_id == ^tid, order_by: c.name)
      end)

  def get!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do: Scope.run(scope, fn -> Repo.get_by!(TimeCondition, id: id, tenant_id: tid) end)

  def change(%TimeCondition{} = tc \\ %TimeCondition{}, attrs \\ %{}),
    do: TimeCondition.changeset(tc, attrs)

  def create(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor),
    do:
      save(
        scope,
        TimeCondition.changeset(%TimeCondition{tenant_id: tid}, attrs),
        &Changes.insert/3,
        actor,
        "time_condition.create"
      )

  def update(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %TimeCondition{tenant_id: tid} = tc,
        attrs,
        actor
      ),
      do:
        save(
          scope,
          TimeCondition.changeset(tc, attrs),
          &Changes.update/3,
          actor,
          "time_condition.update"
        )

  @doc ~s{Forces the condition closed or open ("closed", "open"), or back to its schedule (nil).}
  def set_override(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %TimeCondition{tenant_id: tid} = tc,
        override,
        actor
      )
      when override in [nil, "closed", "open"],
      do:
        save(
          scope,
          Ecto.Changeset.change(tc, override: override),
          &Changes.update/3,
          actor,
          "time_condition.override"
        )

  @doc """
  `*28<code>` from a phone: "closed now" on, or (when forced either way) back to the schedule.
  `{:ok, condition}` with its new override, or `{:error, :not_found}`.
  """
  def toggle(%Scope{kind: :tenant, tenant_id: tid} = scope, code, actor) do
    case Scope.run(scope, fn -> Repo.get_by(TimeCondition, tenant_id: tid, code: code) end) do
      nil -> {:error, :not_found}
      tc -> set_override(scope, tc, if(tc.override, do: nil, else: "closed"), actor)
    end
  end

  def delete(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %TimeCondition{tenant_id: tid} = tc,
        actor
      ) do
    Scope.run(scope, fn ->
      tc
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.foreign_key_constraint(:id,
        name: :dial_rules_time_condition_id_fkey,
        message: "is used by a dial rule"
      )
      |> Changes.delete(actor, "time_condition.delete", %{name: tc.name})
    end)
    |> Changes.announce(tid, "time_conditions")
  end

  defp save(%Scope{tenant_id: tid} = scope, cs, op, actor, action),
    do:
      Scope.run(scope, fn -> op.(cs, actor, action) end)
      |> Changes.announce(tid, "time_conditions")

  ## Holidays

  def list_holidays(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from h in Holiday, where: h.tenant_id == ^tid, order_by: [desc: h.starts_on])
      end)

  def change_holiday(attrs \\ %{}), do: Holiday.changeset(%Holiday{}, attrs)

  def create_holiday(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor),
    do:
      Scope.run(scope, fn ->
        Changes.insert(
          Holiday.changeset(%Holiday{tenant_id: tid}, attrs),
          actor,
          "holiday.create"
        )
      end)
      |> Changes.announce(tid, "time_conditions")

  def delete_holiday(%Scope{kind: :tenant, tenant_id: tid} = scope, id, actor) do
    Scope.run(scope, fn ->
      case Repo.get_by(Holiday, id: id, tenant_id: tid) do
        nil -> {:error, :not_found}
        h -> Changes.delete(Ecto.Changeset.change(h), actor, "holiday.delete", %{name: h.name})
      end
    end)
    |> Changes.announce(tid, "time_conditions")
  end
end
