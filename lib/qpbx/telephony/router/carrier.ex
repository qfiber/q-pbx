defmodule QPBX.Telephony.Router.Carrier do
  @moduledoc false
  # Calls from a carrier: the number (DID, backup numbers), its tenant, the incoming call rules
  # and how the caller shows on phones. Used through `QPBX.Telephony.Router`.
  import QPBX.Telephony.Router.Helpers, only: [fs_text: 1, reject: 1]
  alias QPBX.Core.Numbers
  alias QPBX.Telephony.{Cache, Destinations}
  alias QPBX.Telephony.Call.Trail
  alias QPBX.Telephony.Router.Extensions

  def from_trunk(call, ctx) do
    trunk = ctx.platform.trunks[call.trunk_id]
    rule = (ctx.tenant && ctx.tenant.rule) || ctx.platform.default_rule

    with %{} <- trunk,
         %{} = did <- find_did(call.destination, rule, ctx.dids),
         # A tenant's own trunk delivers only that tenant's numbers.
         true <- is_nil(trunk.tenant_id) or trunk.tenant_id == did.tenant_id,
         %{tenant_id: tid} = main when not is_nil(tid) <- main_did(did, ctx) do
      {:tenant_needed, tid, main, caller_from(call.caller, rule, Map.get(call, :private, false))}
    else
      _ -> reject("UNALLOCATED_NUMBER")
    end
  end

  # Second step for calls from carriers (`QPBX.Telephony.Router.plan_did/3`).
  def plan_did(did, caller, %{tenant: t} = ctx) do
    caller = named(caller, t)
    routed = by_rules(did, caller, t, ctx)

    did
    |> emergency_callback(caller, routed, ctx)
    |> Trail.via(%{type: "number", number: Map.get(did, :number)})
    |> with_music(did)
    |> with_name(caller)
  end

  # Within an hour of an emergency call that showed this number, the extension that made it is
  # rung first, whatever its do not disturb or forwarding; unanswered, the number's own route.
  defp emergency_callback(_did, caller, routed, %{callback_ext: id, tenant: t} = ctx)
       when is_binary(id) do
    case Cache.extension(t, :id, id) do
      nil ->
        routed

      ext ->
        ext
        |> Extensions.ring_now(caller, ctx, routed)
        |> Trail.via(%{type: "emergency_callback", number: ext.number})
    end
  end

  defp emergency_callback(_did, _caller, routed, _ctx), do: routed

  @doc """
  The caller named from the tenant's phonebook (#50), a number it has; a hidden number is not
  looked up. Carriers here send no name, and one sent is not taken (`caller_from/3`).
  """
  def named(%{inbound: e164} = caller, t) when is_binary(e164) do
    case get_in(t, [Access.key(:contacts, %{}), Access.key(:names, %{}), e164]) do
      nil -> caller
      name -> %{caller | name: name}
    end
  end

  def named(caller, _t), do: caller

  # The call process names the caller's own channel too (records, events, push).
  defp with_name(action, %{name: name}) when is_binary(name),
    do: Map.put(action, :caller_name, name)

  defp with_name(action, _caller), do: action

  @doc "The number's own hold music on the action routed for it (`Call.Steps` takes it)."
  def with_music(action, did) do
    case Map.get(did, :hold_prompt_id) do
      nil -> action
      id -> Map.put(action, :hold_prompt, id)
    end
  end

  defp by_rules(did, caller, t, ctx) do
    to_did = fn ->
      Destinations.route(Destinations.of_did(did), caller, ctx, 0, Map.get(did, :number))
    end

    case QPBX.Core.inbound_decision(
           Map.get(t, :inbound_rules),
           did.id,
           Map.get(caller, :inbound, :private)
         ) do
      nil ->
        to_did.()

      %{action: "allow"} ->
        to_did.()

      %{action: "block"} = r ->
        noted(r, reject("CALL_REJECTED"))

      %{action: "send"} = r ->
        noted(r, send_to(r, caller, ctx, did))
    end
  end

  defp noted(r, next) do
    name = r.name || r.pattern || r.match
    action = %{op: :note, note: "incoming rule: " <> fs_text(name), next: next}
    Trail.via(action, %{type: "incoming_rule", name: name})
  end

  defp send_to(r, caller, ctx, did),
    do: Destinations.route(r.destination, caller, ctx, 0, Map.get(did, :number))

  defp find_did(dest, rule, dids) do
    digits = String.trim_leading(dest, "+")

    # As sent (E.164 with or without +), as the tenant dials it, and a national number without
    # its prefix (some carriers send 21234567 for 021234567).
    candidates =
      [
        "+" <> digits
        | for(
            n <- [dest, (rule.national_prefix || "") <> digits],
            {:ok, e164} <- [Numbers.to_e164(n, rule)],
            do: e164
          )
      ]

    Enum.find_value(candidates, &Cache.did(dids, :number, &1))
  end

  def main_did(%{alias_of_id: nil} = did, _ctx), do: did

  def main_did(%{alias_of_id: id}, ctx),
    do: Cache.did(ctx.dids, :id, id)

  # How a carrier's caller shows on phones: the national form at home. `inbound`: who the
  # incoming call rules see (the E.164 number, or :private when withheld or not a number).
  def caller_from(number, rule, private \\ false)

  def caller_from(nil, _rule, _private),
    do: %{number: "anonymous", name: nil, external: nil, inbound: :private}

  def caller_from(number, rule, private) do
    case Numbers.to_e164(number, rule) do
      {:ok, e164} ->
        %{
          number: Numbers.display(e164, rule),
          name: nil,
          external: nil,
          inbound: if(private, do: :private, else: e164)
        }

      :error ->
        %{number: number, name: nil, external: nil, inbound: :private}
    end
  end
end
