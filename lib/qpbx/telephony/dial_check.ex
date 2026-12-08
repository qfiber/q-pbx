defmodule QPBX.Telephony.DialCheck do
  @moduledoc """
  "Try a number": what would happen if an extension (or the tenant's own routing, `ext_id`
  nil) called a number, decided by the same functions and snapshot as a real call (the dial
  rules through `Router.allowed/2`, `Numbers.select_route/2`, the plan's destination classes).

  Returns one of:

    * `%{result: :emergency, number}` (always allowed, the platform's emergency route)
    * `%{result: :internal, number}` (an extension, ring group or feature code: no dial rule)
    * `%{result: :invalid}` (not a number this tenant can dial)
    * `%{result: :own_number, e164}` (one of the tenant's numbers: handled inside)
    * `%{result: :blocked, e164, rule, level}`
    * `%{result: :class_refused, e164, class}` (the plan does not allow that kind of number)
    * `%{result: :no_route, e164, rule, level}`
    * `%{result: :allowed, e164, rule, level, class, route, trunks}` (`rule` nil: no rule matched)
  """
  alias QPBX.Core.Numbers
  alias QPBX.Telephony.{Admission, Cache, Router}

  def explain(tid, ext_id, dialed) when is_binary(dialed) do
    case Cache.tenant(tid) do
      nil -> %{result: :invalid}
      t -> explain(t, ext_id, String.replace(dialed, ~r/[\s\-().\/]/, ""), Cache.platform())
    end
  end

  defp explain(t, ext_id, dialed, platform) do
    cond do
      Enum.any?(platform.emergency, &(&1.number == dialed)) ->
        %{result: :emergency, number: dialed}

      Router.extension(t, dialed) || Enum.any?(t.ring_groups, &(&1.number == dialed)) ||
        Enum.any?(Map.get(t, :conferences, []), &(&1.number == dialed)) ||
          String.starts_with?(dialed, "*") ->
        %{result: :internal, number: dialed}

      true ->
        case Numbers.to_e164(dialed, t.rule) do
          {:ok, e164} -> outside(t, ext_id, e164, platform)
          :error -> %{result: :invalid}
        end
    end
  end

  defp outside(t, ext_id, e164, platform) do
    {action, rule, level} = QPBX.Core.dial_decision(t.dial_rules, ext_id, e164)
    ctx = %{tenant: t, platform: platform, by: ext_id}

    cond do
      Enum.any?(t.dids, &(&1.number == e164)) ->
        %{result: :own_number, e164: e164}

      # The router's own check (it must agree with the decision shown).
      action == :block or Router.allowed(e164, ctx) != :ok ->
        %{result: :blocked, e164: e164, rule: rule, level: level}

      true ->
        routed(t, e164, rule, level, platform)
    end
  end

  defp routed(t, e164, rule, level, platform) do
    class = Numbers.classify(e164, t.rule, platform.classes)

    with true <- Admission.class_allowed?(class, t.tenant.plan) || :class,
         %{} = route <- Numbers.select_route(e164, t.routes) do
      trunks = for id <- route.trunk_ids, tr = platform.trunks[id], tr.enabled, do: tr.name

      if trunks == [],
        do: %{result: :no_route, e164: e164, rule: rule, level: level},
        else: %{
          result: :allowed,
          e164: e164,
          rule: rule,
          level: level,
          class: class,
          route: route.name,
          trunks: trunks
        }
    else
      :class -> %{result: :class_refused, e164: e164, class: class}
      nil -> %{result: :no_route, e164: e164, rule: rule, level: level}
    end
  end
end
