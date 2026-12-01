defmodule QPBX.Core.InboundRules do
  @moduledoc """
  Who may call in (`QPBX.Core.InboundRule`): calls from outside to the tenant's numbers are
  allowed, blocked or sent elsewhere by the caller, for the whole company or one number.

  Deciding a caller (`decide/3`): the most exact matching pattern wins, across the number's
  rules and the company's (the number's when equally exact); with no pattern matching, a
  private caller (no caller ID or withheld) meets the "private" rule; then the "everyone" rule
  (the number's first). No rule: allowed. "Allow only these" is an "everyone: block" rule
  next to allow rules. Internal calls never meet these rules.
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, Destination, DialPattern, Did, InboundRule, Scope}
  alias QPBX.Repo

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(
          from r in InboundRule,
            where: r.tenant_id == ^tid,
            order_by: [r.did_id, r.match, r.pattern]
        )
      end)

  def get!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do: Scope.run(scope, fn -> Repo.get_by!(InboundRule, id: id, tenant_id: tid) end)

  def change(%InboundRule{} = rule, attrs, number_rule),
    do: InboundRule.changeset(rule, attrs, number_rule)

  def create(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor),
    do: save(scope, %InboundRule{tenant_id: tid}, attrs, actor, "inbound_rule.create")

  def update(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %InboundRule{tenant_id: tid} = r,
        attrs,
        actor
      ),
      do: save(scope, r, attrs, actor, "inbound_rule.update")

  def delete(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %InboundRule{tenant_id: tid} = r,
        actor
      ) do
    scope
    |> Scope.run(fn -> r |> Repo.delete() |> audited(actor, "inbound_rule.delete") end)
    |> Changes.announce(tid, "inbound_rules")
  end

  defp save(%Scope{tenant_id: tid} = scope, rule, attrs, actor, action) do
    cs = InboundRule.changeset(rule, attrs, QPBX.Core.number_rule(scope))

    scope
    |> Scope.run(fn ->
      cs
      |> Destination.validate(tid)
      |> own_number(tid)
      |> Repo.insert_or_update()
      |> audited(actor, action)
    end)
    |> Changes.announce(tid, "inbound_rules")
  end

  # The number must be the tenant's.
  defp own_number(cs, tid) do
    Ecto.Changeset.validate_change(cs, :did_id, fn :did_id, id ->
      if Repo.exists?(from d in Did, where: d.id == ^id and d.tenant_id == ^tid),
        do: [],
        else: [did_id: "is not this tenant's"]
    end)
  end

  defp audited({:ok, r} = ok, actor, action) do
    QPBX.Core.audit(actor, action, r, Map.take(r, [:did_id, :match, :pattern, :action, :name]))
    ok
  end

  defp audited(other, _actor, _action), do: other

  ## Deciding

  @doc false
  # For call control's snapshot (inside the tenant's scope): the rules compiled with the
  # tenant's number rule.
  def of(tid, number_rule) do
    for r <- Repo.all(from r in InboundRule, where: r.tenant_id == ^tid),
        compiled <- [compile(r, number_rule)],
        compiled != :error,
        do: %{
          id: r.id,
          name: r.name,
          did_id: r.did_id,
          match: r.match,
          pattern: r.pattern,
          action: r.action,
          destination: %{
            type: r.destination_type,
            id: r.destination_id,
            number: r.destination_number
          },
          compiled: compiled
        }
  end

  defp compile(%{match: "number", pattern: p}, number_rule) do
    case DialPattern.compile(p, number_rule) do
      {:ok, c} -> c
      _ -> :error
    end
  end

  defp compile(_r, _number_rule), do: nil

  @doc """
  The rule that decides a caller (`:private` or an E.164 number) calling a number (its id) of
  the tenant, or nil (allowed: no rule).
  """
  def decide(nil, _did_id, _caller), do: nil

  def decide(rules, did_id, caller) do
    mine = Enum.filter(rules, &(&1.did_id in [nil, did_id]))
    # The number's own rule first when equally exact.
    level = fn r -> if r.did_id == did_id and did_id != nil, do: 1, else: 0 end

    by_pattern =
      if is_binary(caller),
        do:
          mine
          |> Enum.filter(&(&1.match == "number" and DialPattern.matches?(&1.compiled, caller)))
          |> Enum.max_by(
            &{DialPattern.specificity(&1.compiled), level.(&1), &1.action == "block"},
            fn -> nil end
          )

    by_pattern || (caller == :private && pick(mine, "private", level)) ||
      pick(mine, "everyone", level)
  end

  defp pick(rules, match, level),
    do: rules |> Enum.filter(&(&1.match == match)) |> Enum.max_by(level, fn -> nil end)
end
