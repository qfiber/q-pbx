defmodule QPBX.Telephony.Router.Outbound do
  @moduledoc """
  Calls that leave the company (part of `QPBX.Telephony.Router`, reached through it): the
  outside-line prefix (#87), emergency numbers and their routes, a number to E.164 (one of the
  company's own stays inside), the dial rules, and an outbound route's trunks in failover order.
  """
  import QPBX.Telephony.Router.Helpers,
    only: [carrier_leg: 3, carrier_vars: 5, company: 1, fs_text: 1, reject: 1, route_trunks: 2]

  alias QPBX.Core.Numbers
  alias QPBX.Telephony.{Cache, Destinations}
  alias QPBX.Telephony.Call.Trail
  alias QPBX.Telephony.Router.Carrier

  @doc "The emergency route a phone reaches by dialling `raw`, with or without the outside-line prefix (#87)."
  def emergency_dialled(platform, t, raw) do
    {dialed, prefixed} = without_prefix(t, raw)
    emergency_route(platform, t, raw) || (prefixed && emergency_route(platform, t, dialed)) || nil
  end

  @doc """
  A number a phone dialled without the company's outside-line prefix (#87): `{number, true}`
  when it started with the prefix (and more digits followed), else `{number, false}`.
  """
  @spec without_prefix(map() | nil, String.t()) :: {String.t(), boolean()}
  def without_prefix(t, number) do
    prefix = Cache.settings(t).outside_prefix

    if is_binary(prefix) and String.starts_with?(number, prefix) and number != prefix,
      do: {String.replace_prefix(number, prefix, ""), true},
      else: {number, false}
  end

  @doc "Whether an outside number dialled without the prefix is refused (the company's choice)."
  @spec prefix_needed?(map(), boolean()) :: boolean()
  def prefix_needed?(t, prefixed) do
    s = Cache.settings(t)
    not prefixed and is_binary(s.outside_prefix) and s.outside_prefix_only
  end

  @doc """
  The emergency route for a number a phone dialled: one of the company's country (its number
  rule's calling code), or nil.
  """
  def emergency_route(platform, t, dialed) do
    country = (t[:rule] || platform.default_rule).country_code
    Enum.find(platform.emergency, &(&1.number == dialed and &1.country_code == country))
  end

  @doc """
  The bridge string for a company's emergency call to `dialed` showing `number` (its tries
  joined by `|`), or nil when its country has no such route: what FreeSWITCH dials on its own
  while Elixir is down (`QPBX.Telephony.EmergencyFallback`).
  """
  def emergency_dial(platform, %{tenant_id: tid, country_code: cc, number: number}, dialed) do
    with %{} = route <- emergency_route(platform, %{rule: %{country_code: cc}}, dialed) do
      ctx = %{platform: platform, tenant: %{tenant: %{id: tid}}}

      case dials(emergency_call(route, %{external: number}, ctx)) do
        [] -> nil
        tries -> Enum.join(tries, "|")
      end
    end
  end

  defp dials(%{op: :dial, dial: dial, failed: next}), do: [dial | dials(next)]
  defp dials(_), do: []

  @doc false
  def outside_number(target, caller, %{tenant: t} = ctx) do
    if Numbers.special?(target, t.rule),
      do: special(target, caller, ctx),
      else: outside(target, caller, ctx)
  end

  defp outside(target, caller, %{tenant: t} = ctx) do
    case Numbers.to_e164(target, t.rule) do
      {:ok, e164} -> to_number(e164, caller, ctx, 0)
      :error -> reject("UNALLOCATED_NUMBER")
    end
  end

  # A special number (service, star, 1-800...: the numbering rule's list) goes to the carrier as
  # dialled, through the tenant's route for any number (one without prefixes).
  defp special(number, caller, %{tenant: t} = ctx) do
    case t.routes |> Enum.sort_by(& &1.position) |> Enum.find(&(&1.prefixes == [])) do
      nil -> reject("NO_ROUTE_DESTINATION")
      route -> via_route(route, number, number, ctx.platform.home_class, caller, ctx)
    end
  end

  @doc false
  def emergency_call(route, caller, ctx) do
    case ctx.platform.trunks[route.trunk_id] do
      %{enabled: true} = trunk ->
        meta = %{
          e164: route.number,
          class: "emergency",
          emergency: true,
          tenant_id: ctx[:tenant] && ctx.tenant.tenant.id,
          # A call back to the company's number it shows rings this extension first (#57).
          callback: caller.external && %{number: caller.external, ext_id: ctx[:by]}
        }

        trunk_dial(
          emergency_tries(trunk, route.number, caller.external),
          caller.external || trunk.default_caller_id,
          reject("NORMAL_TEMPORARY_FAILURE"),
          meta
        )

      _ ->
        reject("NORMAL_TEMPORARY_FAILURE")
    end
  end

  # The company's number goes with an emergency call, so the service can call back and find its
  # address (#57). A carrier that allows only its own number gets the company's first, then its
  # own if it refuses: a call that goes through matters more than the number it shows.
  defp emergency_tries(%{caller_id_mode: "own_number"} = trunk, number, cid)
       when is_binary(cid) and cid != trunk.default_caller_id,
       do: [{%{trunk | caller_id_mode: "tenant_numbers"}, number}, {trunk, number}]

  defp emergency_tries(trunk, number, _cid), do: [{trunk, number}]

  # An E.164 number: one of the tenant's own (handled inside), or out through a route.
  @doc false
  def to_number(e164, caller, %{tenant: t} = ctx, hops) do
    case Enum.find(t.dids, &(&1.number == e164)) do
      %{} = did ->
        main = Carrier.main_did(did, ctx)

        Destinations.of_did(main)
        |> Destinations.route(
          %{caller | number: caller.external || caller.number},
          company(ctx),
          hops,
          Map.get(main, :number)
        )
        |> Trail.via(%{type: "number", number: e164})
        |> Carrier.with_music(main)

      nil ->
        outbound(e164, caller, ctx)
    end
  end

  @doc false
  def outbound(e164, caller, ctx) do
    case allowed(e164, ctx) do
      :ok ->
        routed(e164, caller, ctx)

      {:pin, rule} when ctx.asks_pin == true ->
        %{op: :dial_pin, rule: rule, then: routed(e164, caller, ctx)}

      {:pin, rule} ->
        blocked(rule)

      {:blocked, rule} ->
        blocked(rule)
    end
  end

  @doc """
  The dial rules for a number placed by `ctx[:by]` (an extension id, or nil) at `ctx[:now]`:
  `:ok`, `{:pin, rule}` (allowed once the caller types one of its PINs, #88) or
  `{:blocked, rule}` (`QPBX.Core.DialRules`).
  """
  def allowed(e164, %{tenant: t} = ctx) do
    case QPBX.Core.dial_decision(
           Map.get(t, :dial_rules),
           ctx[:by],
           e164,
           ctx[:now] || DateTime.utc_now()
         ) do
      {:block, rule, _level} -> {:blocked, rule}
      {:allow, %{pins: [_ | _]} = rule, _level} -> {:pin, rule}
      _ -> :ok
    end
  end

  # The caller hears that it is not allowed; the call record names the rule (none: no rule
  # allows the number).
  defp blocked(rule) do
    %{
      op: :reject,
      cause: "OUTGOING_CALL_BARRED",
      say: "ivr/ivr-not_have_permission.wav",
      note:
        "dial rule: " <>
          if(rule, do: fs_text(rule.name || rule.pattern), else: "none allows it"),
      dial_rule: rule
    }
  end

  defp routed(e164, caller, %{tenant: t} = ctx) do
    case Numbers.select_route(e164, t.routes) do
      nil ->
        reject("NO_ROUTE_DESTINATION")

      route ->
        class = Numbers.classify(e164, t.rule, ctx.platform)
        via_route(route, Numbers.carrier_number(route, e164), e164, class, caller, ctx)
    end
  end

  # A route's enabled trunks in order, the number as the carrier gets it. Call admission checks
  # each try against the number's destination `class`.
  defp via_route(route, number, e164, class, caller, %{tenant: t} = ctx) do
    meta = %{
      e164: e164,
      class: class,
      emergency: false,
      # Recording rules per route (QPBX.Core.RecordingPolicies).
      route_id: route.id,
      tenant_id: t.tenant.id,
      # The calling extension's announcement to whoever answers (#29).
      announce: ctx[:announce],
      # On a call it forwards: only when recorded (#99).
      notice: ctx[:notice],
      ring: Cache.settings(t).outside_ring_seconds
    }

    case route_trunks(route, ctx.platform) do
      [] ->
        reject("NO_ROUTE_DESTINATION")

      trunks ->
        trunks
        |> Enum.map(&{&1, number})
        |> trunk_dial(caller.external, reject("NORMAL_TEMPORARY_FAILURE"), meta)
    end
  end

  # Trunks in order: busy or no answer is final; a carrier failure moves to the next trunk.
  defp trunk_dial([], _cid, last, _meta), do: last

  defp trunk_dial([{trunk, number} | rest], cid, last, meta) do
    class = if meta.emergency, do: nil, else: meta.class
    vars = carrier_vars(trunk, cid, meta[:tenant_id], meta.e164, class)

    %{
      op: :dial,
      dial: carrier_leg(vars, trunk, number),
      # An emergency call never gives up sooner than a minute, whatever the company set.
      timeout: Map.get(meta, :ring, 60),
      trunk_call: meta,
      # Its trunk's own settings (a fax's T.38 mode and ECM; the caller's location on an
      # emergency call).
      trunk_id: trunk.id,
      emergency_location: Map.get(trunk, :emergency_location, "none"),
      busy: reject("USER_BUSY"),
      no_answer: reject("NO_ANSWER"),
      failed: trunk_dial(rest, cid, last, meta)
    }
  end
end
