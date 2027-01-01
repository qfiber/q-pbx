defmodule QPBX.Core.Numbering do
  @moduledoc """
  Number formats (the platform default and tenant overrides), the platform's destination
  class prefixes (including the high-cost list) and emergency routes.
  """
  import Ecto.Query

  alias QPBX.Core.{
    Changes,
    CountrySpecialNumbers,
    Did,
    EmergencyRoute,
    Location,
    NumberClass,
    NumberLocations,
    SharedSettings
  }

  alias QPBX.Core.{NumberRule, Scope, Tenant, Trunk}
  alias QPBX.Repo

  ## Number rules

  @doc """
  The rule in force: the tenant's override, else the platform's (an empty one until it is set;
  companies need it, `QPBX.Core.create_tenant/2`). Special
  numbers are always the platform's, for the rule's country (`list_special/0`): they go to the
  carrier as dialled and as local calls, so a tenant's own list could make any number skip its
  plan's destination classes.
  """
  def rule(%Scope{kind: :tenant, tenant_id: tid} = scope) do
    platform = platform_rule()

    case Scope.run(scope, fn -> Repo.one(from r in NumberRule, where: r.tenant_id == ^tid) end) do
      nil -> platform
      own -> %{own | special_numbers: special_of(own.country_code, platform)}
    end
  end

  def rule(%Scope{kind: :platform}), do: platform_rule()

  @doc "The platform's own rule; without a country code until it is set."
  def platform_rule,
    do: Repo.one(from r in NumberRule, where: is_nil(r.tenant_id)) || %NumberRule{}

  def change_rule(%NumberRule{} = rule, attrs \\ %{}), do: NumberRule.changeset(rule, attrs)

  @doc """
  Saves the scope's own rule: the platform default, or a tenant's override. A tenant cannot change
  its country: calls to it are calls at home, so it could take any country past its plan's
  destination classes (and it decides its emergency routes). `put_tenant_rule/4` does.
  """
  def put_rule(%Scope{kind: :tenant} = scope, attrs, actor),
    do: save_rule(scope, attrs, actor, &keep_country/1)

  def put_rule(%Scope{kind: :platform} = scope, attrs, actor),
    do: with(:ok <- SharedSettings.changeable(), do: save_rule(scope, attrs, actor, & &1))

  @doc "The platform saves a tenant's rule, its country included."
  def put_tenant_rule(%Scope{kind: :platform}, tid, attrs, actor),
    do: save_rule(%Scope{kind: :tenant, tenant_id: tid}, attrs, actor, & &1)

  defp save_rule(%Scope{tenant_id: tid} = scope, attrs, actor, check) do
    # Special numbers are the platform's alone (see rule/1).
    attrs = if tid, do: Map.drop(attrs, ["special_numbers", :special_numbers]), else: attrs
    country = tid && platform_rule().country_code

    Scope.run(scope, fn ->
      old = Repo.one(from r in NumberRule, where: ^dynamic_tenant(tid))

      (old || %NumberRule{tenant_id: tid, country_code: country})
      |> NumberRule.changeset(attrs)
      |> check.()
      |> Changes.save(actor, "number_rule.#{if old, do: "update", else: "create"}")
    end)
    |> Changes.announce(tid, "number_rules")
  end

  defp keep_country(cs) do
    if Ecto.Changeset.get_change(cs, :country_code),
      do: Ecto.Changeset.add_error(cs, :country_code, "is set by the platform"),
      else: cs
  end

  @doc """
  A tenant goes back to the platform default; `{:error, :other_country}` for one the platform put
  in another country (`reset_tenant_rule/3` does).
  """
  def reset_rule(%Scope{kind: :tenant} = scope, actor) do
    if rule(scope).country_code == platform_rule().country_code,
      do: delete_rule(scope, actor),
      else: {:error, :other_country}
  end

  def reset_tenant_rule(%Scope{kind: :platform}, tid, actor),
    do: delete_rule(%Scope{kind: :tenant, tenant_id: tid}, actor)

  defp delete_rule(%Scope{tenant_id: tid} = scope, actor) do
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

  ## Special numbers of other countries (platform)

  defp special_of(country, %{country_code: country, special_numbers: numbers}), do: numbers

  defp special_of(country, _platform) do
    case Repo.get_by(CountrySpecialNumbers, country_code: country) do
      nil -> []
      %{numbers: numbers} -> numbers
    end
  end

  def list_special, do: Repo.all(from s in CountrySpecialNumbers, order_by: s.country_code)

  def change_special(attrs \\ %{}),
    do: CountrySpecialNumbers.changeset(%CountrySpecialNumbers{}, attrs)

  @doc "Saves a country's special numbers, in place of the ones it had."
  def put_special(%Scope{kind: :platform} = scope, attrs, actor),
    do: with(:ok <- SharedSettings.changeable(), do: save_special(scope, attrs, actor))

  defp save_special(scope, attrs, actor) do
    country = Ecto.Changeset.get_field(change_special(attrs), :country_code)

    Scope.run(scope, fn ->
      old = country && Repo.get_by(CountrySpecialNumbers, country_code: country)

      (old || %CountrySpecialNumbers{})
      |> CountrySpecialNumbers.changeset(attrs)
      |> not_the_platforms()
      |> Changes.save(actor, "special_numbers.save")
    end)
    |> Changes.announce(nil, "number_rules")
  end

  defp not_the_platforms(cs) do
    if Ecto.Changeset.get_field(cs, :country_code) == platform_rule().country_code,
      do:
        Ecto.Changeset.add_error(
          cs,
          :country_code,
          "is the platform's own: its special numbers are in the number format"
        ),
      else: cs
  end

  def delete_special(%Scope{kind: :platform} = scope, id, actor) do
    with :ok <- SharedSettings.changeable() do
      Scope.run(scope, fn ->
        Changes.delete(Repo.get!(CountrySpecialNumbers, id), actor, "special_numbers.delete")
      end)
      |> Changes.announce(nil, "number_rules")
    end
  end

  ## Destination class prefixes (platform)

  def list_classes, do: Repo.all(from c in NumberClass, order_by: c.prefix)
  def change_class(attrs \\ %{}), do: NumberClass.changeset(%NumberClass{}, attrs)

  def create_class(%Scope{kind: :platform} = scope, attrs, actor) do
    with :ok <- SharedSettings.changeable() do
      Scope.run(scope, fn ->
        %NumberClass{}
        |> NumberClass.changeset(attrs)
        |> Changes.insert(actor, "number_class.create")
      end)
      |> Changes.announce(nil, "number_classes")
    end
  end

  def delete_class(%Scope{kind: :platform} = scope, id, actor) do
    with :ok <- SharedSettings.changeable() do
      Scope.run(scope, fn ->
        Changes.delete(Repo.get!(NumberClass, id), actor, "number_class.delete")
      end)
      |> Changes.announce(nil, "number_classes")
    end
  end

  ## Emergency routes (platform)

  def list_emergency,
    do: Repo.all(from e in EmergencyRoute, order_by: [e.country_code, e.number])

  @doc """
  The emergency numbers of tenant `tid`'s country (its number rule's calling code, else the
  platform's): a phone dialling one calls the emergency service, so nothing inside may have it.
  """
  def emergency_numbers(tid) do
    case Repo.one(from r in NumberRule, where: r.tenant_id == ^tid, select: r.country_code) ||
           platform_rule().country_code do
      nil ->
        []

      cc ->
        Repo.all(
          from e in EmergencyRoute,
            where: e.enabled and e.country_code == ^cc,
            order_by: e.number,
            select: e.number
        )
    end
  end

  @doc """
  Numbers inside a company that are also an emergency number of its country, unreachable from
  its phones (an emergency route added after them): `[%{tenant, numbers}]`.
  """
  def emergency_clashes do
    for t <- Repo.all(from t in Tenant, order_by: t.name),
        emergency = emergency_numbers(t.id),
        emergency != [],
        used = QPBX.Core.Dialable.used(t.id, emergency),
        used != [],
        do: %{tenant: t, numbers: Enum.sort(Enum.uniq(used))}
  end

  def change_emergency(attrs \\ %{}),
    do:
      EmergencyRoute.changeset(%EmergencyRoute{country_code: platform_rule().country_code}, attrs)

  @doc """
  Every company's country (its number rule's calling code, else the platform's) and its first
  number (nil when it has none): what FreeSWITCH needs to place emergency calls on its own.
  """
  def emergency_callers do
    default = platform_rule().country_code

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
  country, how many companies' numbers have no carrier address (`unaddressed`, #62); the
  companies with an emergency number inside (`clashes`: `%{tenant, numbers}`). Whether a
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

    %{
      uncovered: uncovered,
      routes: routes,
      located: located,
      unaddressed: unaddressed,
      clashes: for(c <- emergency_clashes(), do: %{tenant: c.tenant.name, numbers: c.numbers})
    }
  end

  # A platform without a country has no emergency numbers.
  def emergency_route?(country_code) do
    case country_code || platform_rule().country_code do
      nil ->
        true

      cc ->
        Repo.exists?(
          from e in EmergencyRoute,
            join: t in Trunk,
            on: t.id == e.trunk_id,
            where: e.enabled and t.enabled and e.country_code == ^cc
        )
    end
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
