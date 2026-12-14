defmodule QPBX.Core.Numbering do
  @moduledoc """
  Number formats (the platform default and tenant overrides), the platform's destination
  class prefixes (including the high-cost list) and emergency routes.
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, Did, EmergencyRoute, Location, NumberClass, NumberLocations}
  alias QPBX.Core.{NumberRule, Scope, Tenant, Trunk}
  alias QPBX.Repo

  ## Number rules

  @doc """
  The rule in force: the tenant's override, else the platform default, else Israel's. Special
  numbers are always the platform's: they go to the carrier as dialled and as local calls, so a
  tenant's own list could make any number skip its plan's destination classes.
  """
  def rule(%Scope{kind: :tenant, tenant_id: tid} = scope) do
    platform = platform_rule()

    case Scope.run(scope, fn -> Repo.one(from r in NumberRule, where: r.tenant_id == ^tid) end) do
      nil -> platform
      own -> %{own | special_numbers: platform.special_numbers}
    end
  end

  def rule(%Scope{kind: :platform}), do: platform_rule()

  defp platform_rule,
    do: Repo.one(from r in NumberRule, where: is_nil(r.tenant_id)) || NumberRule.israel_default()

  def change_rule(%NumberRule{} = rule, attrs \\ %{}), do: NumberRule.changeset(rule, attrs)

  @doc "Saves the scope's own rule (a tenant override, or the platform default)."
  def put_rule(%Scope{} = scope, attrs, actor) do
    tid = scope.tenant_id
    # Special numbers are the platform's alone (see rule/1).
    attrs = if tid, do: Map.drop(attrs, ["special_numbers", :special_numbers]), else: attrs

    Scope.run(scope, fn ->
      case Repo.one(from r in NumberRule, where: ^dynamic_tenant(tid)) do
        nil ->
          %NumberRule{tenant_id: tid}
          |> NumberRule.changeset(attrs)
          |> Changes.insert(actor, "number_rule.create")

        rule ->
          rule |> NumberRule.changeset(attrs) |> Changes.update(actor, "number_rule.update")
      end
    end)
    |> Changes.announce(tid, "number_rules")
  end

  @doc "A tenant goes back to the platform default."
  def reset_rule(%Scope{kind: :tenant, tenant_id: tid} = scope, actor) do
    Scope.run(scope, fn ->
      case Repo.one(from r in NumberRule, where: r.tenant_id == ^tid) do
        nil -> {:ok, nil}
        rule -> Changes.delete(rule, actor, "number_rule.delete")
      end
    end)
    |> Changes.announce(tid, "number_rules")
  end

  defp dynamic_tenant(nil), do: dynamic([r], is_nil(r.tenant_id))
  defp dynamic_tenant(tid), do: dynamic([r], r.tenant_id == ^tid)

  ## Destination class prefixes (platform)

  def list_classes, do: Repo.all(from c in NumberClass, order_by: c.prefix)
  def change_class(attrs \\ %{}), do: NumberClass.changeset(%NumberClass{}, attrs)

  def create_class(%Scope{kind: :platform} = scope, attrs, actor) do
    Scope.run(scope, fn ->
      %NumberClass{}
      |> NumberClass.changeset(attrs)
      |> Changes.insert(actor, "number_class.create")
    end)
    |> Changes.announce(nil, "number_classes")
  end

  def delete_class(%Scope{kind: :platform} = scope, id, actor) do
    Scope.run(scope, fn ->
      Changes.delete(Repo.get!(NumberClass, id), actor, "number_class.delete")
    end)
    |> Changes.announce(nil, "number_classes")
  end

  ## Emergency routes (platform)

  def list_emergency,
    do: Repo.all(from e in EmergencyRoute, order_by: [e.country_code, e.number])

  def change_emergency(attrs \\ %{}),
    do: EmergencyRoute.changeset(%EmergencyRoute{country_code: platform_country()}, attrs)

  # A route given no country is for the platform's own (its number rule's, else Israel's).
  defp platform_country,
    do:
      Repo.one(from r in NumberRule, where: is_nil(r.tenant_id), select: r.country_code) ||
        NumberRule.israel_default().country_code

  @doc """
  Every company's country (its number rule's calling code, else the platform's) and its first
  number (nil when it has none): what FreeSWITCH needs to place emergency calls on its own.
  """
  def emergency_callers do
    default = platform_country()

    rules =
      Map.new(
        Repo.all(
          from r in NumberRule,
            where: not is_nil(r.tenant_id),
            select: {r.tenant_id, r.country_code}
        )
      )

    numbers =
      Map.new(
        Repo.all(
          from d in Did,
            where: not is_nil(d.tenant_id) and is_nil(d.alias_of_id),
            group_by: d.tenant_id,
            select: {d.tenant_id, min(d.number)}
        )
      )

    for id <- Repo.all(from t in Tenant, select: t.id),
        do: %{tenant_id: id, country_code: rules[id] || default, number: numbers[id]}
  end

  @doc """
  What could stop a company's emergency calls, as far as Core knows (#60): the countries
  companies are in that have no enabled emergency route (`uncovered`, calling codes); the
  enabled routes with their trunk (`routes`: `%{id, number, country_code, trunk_id, trunk_name,
  trunk_enabled, trunk_location}`; a deleted trunk is not enabled; `trunk_location` its
  `emergency_location`); the countries where some company has a location (`located`); and per
  country, how many companies' numbers have no carrier address (`unaddressed`, #62). Whether a
  trunk is up is the edge's to say.
  """
  def emergency_coverage do
    callers = emergency_callers()
    country = Map.new(callers, &{&1.tenant_id, &1.country_code})

    routes =
      Repo.all(
        from e in EmergencyRoute,
          left_join: t in Trunk,
          on: t.id == e.trunk_id,
          where: e.enabled,
          order_by: [e.country_code, e.number],
          select: %{
            id: e.id,
            number: e.number,
            country_code: e.country_code,
            trunk_id: e.trunk_id,
            trunk_name: t.name,
            trunk_enabled: coalesce(t.enabled, false),
            trunk_location: coalesce(t.emergency_location, "none")
          }
      )

    covered = MapSet.new(routes, & &1.country_code)

    located =
      Repo.all(from(l in Location, distinct: true, select: l.tenant_id))
      |> Enum.map(&country[&1])
      |> Enum.uniq()
      |> Enum.sort()

    unaddressed =
      for(%{location: nil} = r <- NumberLocations.list(%Scope{kind: :platform}), do: r.tenant_id)
      |> Enum.frequencies_by(&country[&1])

    uncovered =
      callers
      |> Enum.map(& &1.country_code)
      |> Enum.uniq()
      |> Enum.reject(&MapSet.member?(covered, &1))
      |> Enum.sort()

    %{uncovered: uncovered, routes: routes, located: located, unaddressed: unaddressed}
  end

  def create_emergency(%Scope{kind: :platform} = scope, attrs, actor) do
    Scope.run(scope, fn ->
      cs = change_emergency(attrs)
      trunk_id = Ecto.Changeset.get_field(cs, :trunk_id)

      platform? =
        trunk_id &&
          Repo.exists?(from t in Trunk, where: t.id == ^trunk_id and is_nil(t.tenant_id))

      cs =
        if platform?,
          do: cs,
          else: Ecto.Changeset.add_error(cs, :trunk_id, "must be a platform trunk")

      Changes.insert(cs, actor, "emergency_route.create")
    end)
    |> Changes.announce(nil, "emergency_routes")
  end

  def delete_emergency(%Scope{kind: :platform} = scope, id, actor) do
    Scope.run(scope, fn ->
      Changes.delete(Repo.get!(EmergencyRoute, id), actor, "emergency_route.delete")
    end)
    |> Changes.announce(nil, "emergency_routes")
  end
end
