defmodule QPBX.Core.DialRules do
  @moduledoc """
  Who can call what. Rules allow or block numbers by a pattern written the way people dial
  (`QPBX.Core.DialPattern`), for everyone in the tenant, a permission group (`DialGroup`) or
  one extension.

  Deciding a number for an extension (`decide/3`): the extension's own rules first, then its
  group's, then everyone's; at the first of these levels with a matching rule, the most exact
  pattern wins (a block over an allow when equally exact). No match anywhere: blocked, as an
  outside number goes out only when a rule allows it (and the plan's destination classes and
  limits allow it too). Order of entry never matters. A rule with a time condition is passed
  over while it is closed (#88); an allow rule with PINs lets the call through once the caller
  types one (call control asks; `decide/4` returns the rule with its PINs' hashes).
  Emergency numbers do not reach the rules.
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, DialGroup, DialPattern, DialRule, Extension, Holiday, Numbers}
  alias QPBX.Core.{Owned, Scope, Tenant, TimeCondition}
  alias QPBX.Repo

  ## Reading

  def list_rules(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from r in DialRule, where: r.tenant_id == ^tid, order_by: [r.pattern])
      end)

  def list_groups(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from g in DialGroup, where: g.tenant_id == ^tid, order_by: g.name)
      end)

  def get_rule!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do: Scope.run(scope, fn -> Repo.get_by!(DialRule, id: id, tenant_id: tid) end)

  def get_group!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do: Scope.run(scope, fn -> Repo.get_by!(DialGroup, id: id, tenant_id: tid) end)

  def change_rule(%DialRule{} = rule, attrs, number_rule),
    do: DialRule.changeset(rule, attrs, number_rule)

  def change_group(%DialGroup{} = group, attrs \\ %{}), do: DialGroup.changeset(group, attrs)

  ## Rules

  def create_rule(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    cs = DialRule.changeset(%DialRule{tenant_id: tid}, attrs, QPBX.Core.number_rule(scope))

    scope
    |> Scope.run(fn -> cs |> owned(tid) |> Changes.insert(actor, "dial_rule.create") end)
    |> Changes.announce(tid, "dial_rules")
  end

  def update_rule(%Scope{kind: :tenant, tenant_id: tid} = scope, %DialRule{} = rule, attrs, actor) do
    cs = DialRule.changeset(rule, attrs, QPBX.Core.number_rule(scope))

    scope
    |> Scope.run(fn -> cs |> owned(tid) |> Changes.update(actor, "dial_rule.update") end)
    |> Changes.announce(tid, "dial_rules")
  end

  def delete_rule(%Scope{kind: :tenant, tenant_id: tid} = scope, %DialRule{} = rule, actor) do
    scope
    |> Scope.run(fn -> Changes.delete(rule, actor, "dial_rule.delete", summary(rule)) end)
    |> Changes.announce(tid, "dial_rules")
  end

  # A group or an extension of this tenant; its time condition too.
  defp owned(cs, tid) do
    cs
    |> Owned.validate(:time_condition_id, TimeCondition, tid)
    |> Ecto.Changeset.validate_change(:target_id, fn :target_id, id ->
      schema =
        case Ecto.Changeset.get_field(cs, :target_type) do
          "group" -> DialGroup
          _ -> Extension
        end

      if Owned.owned?(schema, tid, id),
        do: [],
        else: [target_id: "is not this organization's"]
    end)
  end

  defp summary(rule),
    do: Map.take(rule, [:pattern, :action, :name, :target_type, :target_id, :time_condition_id])

  ## Groups

  def create_group(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor),
    do:
      save_group(
        scope,
        DialGroup.changeset(%DialGroup{tenant_id: tid}, attrs),
        actor,
        "dial_group.create"
      )

  def update_group(%Scope{kind: :tenant} = scope, %DialGroup{} = group, attrs, actor),
    do: save_group(scope, DialGroup.changeset(group, attrs), actor, "dial_group.update")

  # The extensions must be the tenant's; an extension joining leaves its other group.
  defp save_group(%Scope{tenant_id: tid} = scope, cs, actor, action) do
    scope
    |> Scope.run(fn ->
      ids = Ecto.Changeset.get_field(cs, :extension_ids)
      cs = Owned.extensions(cs, :extension_ids, ids, tid)

      with {:ok, group} <- Repo.insert_or_update(cs) do
        leave_others(tid, group)

        QPBX.Core.audit(actor, action, group, %{
          name: group.name,
          extension_ids: group.extension_ids
        })

        {:ok, group}
      end
    end)
    |> Changes.announce(tid, "dial_rules")
  end

  defp leave_others(tid, %DialGroup{id: id, extension_ids: ids}) do
    for other <- Repo.all(from g in DialGroup, where: g.tenant_id == ^tid and g.id != ^id),
        Enum.any?(other.extension_ids, &(&1 in ids)),
        do:
          other
          |> Ecto.Changeset.change(extension_ids: other.extension_ids -- ids)
          |> Repo.update!()
  end

  @doc "Deletes a group and its rules; its extensions follow everyone's rules again."
  def delete_group(%Scope{kind: :tenant, tenant_id: tid} = scope, %DialGroup{} = group, actor) do
    scope
    |> Scope.run(fn ->
      Repo.delete_all(
        from r in DialRule,
          where: r.tenant_id == ^tid and r.target_type == "group" and r.target_id == ^group.id
      )

      with {:ok, _} = ok <- Repo.delete(group) do
        QPBX.Core.audit(actor, "dial_group.delete", group, %{name: group.name})
        ok
      end
    end)
    |> Changes.announce(tid, "dial_rules")
  end

  ## Presets

  @doc """
  One-click starting points, written with the tenant's own prefixes: `[%{key, rules}]` where
  each rule is `{pattern, action, name_key}`; the caller names them in the user's language.
  "Only <class>" (`only_mobile`) is offered for each destination class with prefixes at home.
  """
  def presets(number_rule) do
    intl = hd(number_rule.international_prefixes)

    [
      %{key: "all_outside", rules: [{"+.", "allow", :outside}]},
      %{key: "no_abroad", rules: [{intl <> ".", "block", :abroad}]},
      %{key: "no_outside", rules: [{"+.", "block", :outside}]}
    ] ++
      only_presets(number_rule)
  end

  # "Only <class>", for each class with prefixes at home.
  defp only_presets(number_rule) do
    home = "+#{number_rule.country_code}"

    at_home =
      QPBX.Core.list_number_classes()
      |> Enum.filter(&String.starts_with?(&1.prefix, home))
      |> Enum.group_by(& &1.class, &Numbers.display(&1.prefix, number_rule))

    for %{key: class} <- QPBX.Core.list_destination_classes(), prefixes = at_home[class] do
      allow = for p <- prefixes, do: {p <> ".", "allow", {:class, class}}
      %{key: "only_" <> class, rules: [{"+.", "block", :outside} | allow]}
    end
  end

  @doc """
  Adds a preset's rules for a target (rules already there for the same pattern stay); `names`:
  `%{name_key => name}`.
  """
  def apply_preset(%Scope{} = scope, key, target_type, target_id, names, actor) do
    rule = QPBX.Core.number_rule(scope)

    case Enum.find(presets(rule), &(&1.key == key)) do
      nil ->
        {:error, :unknown_preset}

      preset ->
        existing =
          for r <- list_rules(scope),
              r.target_type == target_type and r.target_id == target_id,
              do: r.pattern

        results =
          for {pattern, action, name_key} <- preset.rules,
              DialPattern.normalize(pattern) not in existing,
              do:
                create_rule(
                  scope,
                  %{
                    target_type: target_type,
                    target_id: target_id,
                    pattern: pattern,
                    action: action,
                    name: names[name_key]
                  },
                  actor
                )

        case Enum.find(results, &match?({:error, _}, &1)) do
          nil -> {:ok, length(results)}
          error -> error
        end
    end
  end

  ## Deciding

  @doc false
  # For call control's snapshot (inside the tenant's scope): the rules compiled with the
  # tenant's number rule, by level, and each extension's group; the time conditions rules hold
  # in, the holidays and time zone they are read in.
  def of(tid, number_rule) do
    times = Map.new(Repo.all(from c in TimeCondition, where: c.tenant_id == ^tid), &{&1.id, &1})

    rules =
      for r <- Repo.all(from r in DialRule, where: r.tenant_id == ^tid),
          {:ok, p} <- [DialPattern.compile(r.pattern, number_rule)],
          do: %{
            id: r.id,
            name: r.name,
            pattern: r.pattern,
            action: r.action,
            target_type: r.target_type,
            target_id: r.target_id,
            time: r.time_condition_id && times[r.time_condition_id],
            pins: for(p <- r.pins, do: %{name: p.name, hash: p.pin_hash}),
            compiled: p
          }

    by = fn type ->
      rules |> Enum.filter(&(&1.target_type == type)) |> Enum.group_by(& &1.target_id)
    end

    %{
      zone: Repo.one(from t in Tenant, where: t.id == ^tid, select: t.timezone) || "Etc/UTC",
      holidays:
        if(times == %{}, do: [], else: Repo.all(from h in Holiday, where: h.tenant_id == ^tid)),
      tenant: Enum.filter(rules, &(&1.target_type == "tenant")),
      groups: by.("group"),
      extensions: by.("extension"),
      members:
        for(
          g <- Repo.all(from g in DialGroup, where: g.tenant_id == ^tid),
          e <- g.extension_ids,
          into: %{},
          do: {e, g.id}
        )
    }
  end

  @doc """
  Whether an extension (its id, or nil for calls the tenant's routing places) may call an
  E.164 number: `{:allow | :block, rule | nil, level}`; `level` is `:extension`, `:group`,
  `:tenant` or nil when no rule matched (blocked: no rule allows it). A rule whose time
  condition is closed at `now` is passed over; an allowing rule's `pins` (name and hash) are
  what the caller must type one of.
  """
  def decide(compiled, ext_id, e164, now \\ DateTime.utc_now())
  def decide(nil, _ext_id, _e164, _now), do: {:block, nil, nil}

  def decide(compiled, ext_id, e164, now) do
    group = ext_id && compiled.members[ext_id]

    [
      {:extension, ext_id && compiled.extensions[ext_id]},
      {:group, group && compiled.groups[group]},
      {:tenant, compiled.tenant}
    ]
    |> Enum.find_value({:block, nil, nil}, fn {level, rules} ->
      case rules |> List.wrap() |> Enum.filter(&holds?(&1, compiled, now)) |> best(e164) do
        nil -> nil
        rule -> {String.to_existing_atom(rule.action), rule, level}
      end
    end)
  end

  defp holds?(rule, compiled, now) do
    case Map.get(rule, :time) do
      nil ->
        true

      tc ->
        TimeCondition.open?(
          tc,
          Map.get(compiled, :holidays, []),
          now,
          Map.get(compiled, :zone, "Etc/UTC")
        )
    end
  end

  defp best(rules, e164) do
    rules
    |> Enum.filter(&DialPattern.matches?(&1.compiled, e164))
    |> Enum.max_by(&{DialPattern.specificity(&1.compiled), &1.action == "block"}, fn -> nil end)
  end
end
