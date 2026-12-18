defmodule QPBX.Telephony.Router do
  @moduledoc """
  Decides what happens to a new call. Pure: takes the call and a configuration snapshot, and
  returns an action tree the call process walks:

    * `%{op: :dial, dial: dial_string, timeout: seconds, busy: action, no_answer: action, failed: action}`
      answered ends the call normally; otherwise the matching branch runs.
    * `%{op: :reject, cause: freeswitch_cause}`
    * `%{op: :voicemail, ext_id, ext_number, reason: :busy | :unavailable, otherwise: action}`
      the extension's mailbox takes a message (`otherwise` when it has none);
    * feature codes (`QPBX.Telephony.Features`, the tenant's codes): `%{op: :voicemail_menu}`,
      `%{op: :feature, change: {field, value}}`, `%{op: :pickup, ext_id}`,
      `%{op: :toggle_time_condition, code: n}`, `%{op: :agent, what, for}`, the echo test;
    * `%{op: :page, legs: dial_strings}`: one way to desk phones (`QPBX.Telephony.Paging`).

  Covered: phone to extension (all its devices ring), phone to an outside number (outbound
  route, trunks in failover order, caller ID per trunk), emergency numbers, carrier to a
  number (DID, backup numbers, its destination), and the extension features: do not disturb,
  call waiting, forwarding (always, busy, no answer) and follow-me.
  """
  import QPBX.Telephony.Router.Helpers,
    only: [
      device_extension: 2,
      outside_caller_id: 2,
      carrier_from: 1,
      carrier_leg: 3
    ]

  alias QPBX.Core.Numbers
  alias QPBX.Telephony.{Cache, Destinations, Paging}
  alias QPBX.Telephony.Call.Trail
  alias QPBX.Telephony.Router.{Carrier, Extensions, Helpers}

  @type call :: %{
          required(:source) => :device | :trunk | :reach,
          required(:destination) => String.t(),
          optional(:tenant_id) => String.t() | nil,
          optional(:auth_user) => String.t() | nil,
          optional(:trunk_id) => String.t() | nil,
          optional(:caller) => String.t() | nil
        }

  @doc """
  `ctx`: `%{tenant: tenant snapshot | nil, platform: platform snapshot, dids: `Cache.dids/0` (or %{number => did}),
  in_use: MapSet of extension ids on a call}`.
  """
  def plan(%{source: :device} = call, %{tenant: t} = ctx) when not is_nil(t) do
    case device_extension(t, call.auth_user) do
      nil -> reject("CALL_REJECTED")
      from -> from_device(call, from, ctx)
    end
  end

  def plan(%{source: :trunk} = call, ctx), do: Carrier.from_trunk(call, ctx)
  def plan(_call, _ctx), do: reject("CALL_REJECTED")

  ## From a phone

  defp from_device(call, from, %{tenant: t} = ctx) do
    {dialed, prefixed} = without_prefix(t, call.destination)
    # Dial rules are decided for the extension that places a call (`by`).
    # Only the phone placing the call can type a dial rule's PIN (`asks_pin`).
    ctx =
      Map.merge(ctx, %{by: from.id, announce: Map.get(from, :announce_prompt_id), asks_pin: true})

    caller = phone_caller(from, t)

    case emergency_dialled(ctx.platform, t, call.destination) do
      nil -> plan_target(dialed, caller, Map.put(ctx, :prefixed, prefixed))
      emergency -> emergency_call(emergency, caller, ctx)
    end
  end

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

  @doc """
  Where a call goes when it is transferred (a REFER) or redirected (a 302) to `target`: the
  same rules as a phone dialling it, with the call's original caller. A transferred carrier
  call stays within the number's tenant.
  """
  def transfer(%{source: :device} = call, target, ctx),
    do: plan(%{call | destination: target}, Map.put(ctx, :transfer, true))

  def transfer(%{source: source} = call, target, %{tenant: t} = ctx)
      when source in [:trunk, :reach] and not is_nil(t) do
    # A phone transferring it may dial the outside-line prefix (#87).
    {target, prefixed} = without_prefix(t, target)

    plan_target(
      target,
      trunk_caller(call, t),
      Map.merge(ctx, %{transfer: true, prefixed: prefixed})
    )
  end

  def transfer(_call, _target, _ctx), do: reject("CALL_REJECTED")

  defp trunk_caller(%{source: :reach} = call, t), do: QPBX.Telephony.Call.Reach.caller(call, t)
  defp trunk_caller(call, t), do: call.caller |> Carrier.caller_from(t.rule) |> Carrier.named(t)

  @doc """
  Where an AI voice agent may send its caller (`QPBX.Telephony.VoiceAgents`): one of the company's
  extensions, ring groups or queues by its number; nil for anything else (an outside number, a
  feature code, a conference room, an emergency number).
  """
  def agent_transfer(call, target, %{tenant: t} = ctx) do
    case Helpers.dialable(t, target) do
      %kind{} when kind in [QPBX.Core.Conference, QPBX.Core.PagingGroup] -> nil
      nil -> nil
      _ -> plan_number(target, transferred_caller(call, t), company(ctx))
    end
  end

  defp transferred_caller(%{source: source} = call, t) when source in [:trunk, :reach],
    do: trunk_caller(call, t)

  defp transferred_caller(call, t), do: t |> device_extension(call.auth_user) |> phone_caller(t)

  defp phone_caller(from, t),
    do: %{number: from.number, name: from.name, external: outside_caller_id(from, t)}

  # After the outside-line prefix, only an outside number (#87).
  defp plan_target(target, caller, %{prefixed: true} = ctx),
    do: outside_number(target, caller, ctx)

  # A destination inside a tenant: a feature code, an extension, a ring group, or a number.
  defp plan_target(target, caller, %{tenant: t} = ctx) do
    case QPBX.Telephony.Features.plan(target, t) do
      nil -> plan_dialled(target, caller, ctx)
      {:intercom, number} -> Paging.intercom(number, caller, ctx)
      {:page, number} -> Paging.page(number, caller, ctx)
      action -> action
    end
  end

  defp plan_dialled(target, caller, %{tenant: t} = ctx) do
    case parking(t, target, ctx[:transfer]) do
      nil -> plan_number(target, caller, ctx)
      action -> action
    end
  end

  # Call parking (QPBX.Telephony.Parked): a call transferred to the park number takes the first
  # free slot, to a slot that slot; a phone dialling a slot takes the call parked there.
  defp parking(t, target, transfer) do
    case Map.get(t, :parking) do
      %{enabled: true} = lot -> park_or_take(lot, QPBX.Core.parking_slots(lot), target, transfer)
      _ -> nil
    end
  end

  defp park_or_take(%{number: target} = lot, slots, target, true),
    do: %{op: :park, slot: nil, slots: slots, lot: lot}

  defp park_or_take(%{number: target}, _slots, target, _dialled), do: reject("UNALLOCATED_NUMBER")

  defp park_or_take(lot, slots, target, transfer) do
    cond do
      target not in slots -> nil
      transfer -> %{op: :park, slot: target, slots: slots, lot: lot}
      true -> %{op: :retrieve, slot: target}
    end
  end

  defp plan_number(target, caller, %{tenant: t} = ctx) do
    case Helpers.dialable(t, target) do
      %QPBX.Core.RingGroup{} = group ->
        QPBX.Telephony.RingGroups.route(group, caller, company(ctx), 0)

      %QPBX.Core.Queue{} = q ->
        QPBX.Telephony.Destinations.queue(q, caller, company(ctx), 0)

      %QPBX.Core.Conference{} = room ->
        %{op: :conference, room: room}

      %QPBX.Core.PagingGroup{} = group ->
        Paging.group(group, caller, ctx)

      %{} = ext ->
        ring_extension(ext, caller, ctx, 0)

      nil ->
        not_short(target, caller, ctx)
    end
  end

  # A speed dial of the phonebook calls its contact's main number (#50); else a number outside.
  defp not_short(target, caller, %{tenant: t} = ctx) do
    speed_dials = get_in(t, [Access.key(:contacts, %{}), Access.key(:speed_dials, %{})])

    cond do
      e164 = speed_dials[target] -> to_number(e164, caller, ctx, 0)
      ctx[:by] && prefix_needed?(t, false) -> reject("UNALLOCATED_NUMBER")
      true -> outside_number(target, caller, ctx)
    end
  end

  defp outside_number(target, caller, %{tenant: t} = ctx) do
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
      nil ->
        reject("NO_ROUTE_DESTINATION")

      route ->
        trunks =
          for id <- route.trunk_ids,
              trunk = ctx.platform.trunks[id],
              trunk.enabled,
              do: {trunk, number}

        meta = %{
          e164: number,
          class: ctx.platform.home_class,
          emergency: false,
          route_id: route.id,
          tenant_id: t.tenant.id,
          # The calling extension's announcement to whoever answers (#29).
          announce: ctx[:announce]
        }

        if trunks == [],
          do: reject("NO_ROUTE_DESTINATION"),
          else: trunk_dial(trunks, caller.external, reject("NORMAL_TEMPORARY_FAILURE"), meta)
    end
  end

  # The echo test: a FreeSWITCH loopback channel that plays a short tone prompt, then echoes
  # (QPBX.Telephony.Dialplan serves it to loopback channels only). Bridged like any answered
  # call, so transfers to and from it work.
  @doc false
  def echo(language) do
    %{
      op: :dial,
      dial: "loopback/#{QPBX.Telephony.Dialplan.echo_destination(language)}/public/XML",
      timeout: 10,
      busy: reject("USER_BUSY"),
      no_answer: reject("NO_ANSWER"),
      failed: reject("NORMAL_TEMPORARY_FAILURE")
    }
  end

  defp emergency_call(route, caller, ctx) do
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
  defp to_number(e164, caller, %{tenant: t} = ctx, hops) do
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

  # Calls the tenant's routing places (a ring group, a number's destination, an IVR) follow
  # the dial rules for everyone.
  defp company(ctx), do: Map.drop(ctx, [:by, :asks_pin])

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
          if(rule, do: Helpers.fs_text(rule.name || rule.pattern), else: "none allows it"),
      dial_rule: rule
    }
  end

  defp routed(e164, caller, %{tenant: t} = ctx) do
    case Numbers.select_route(e164, t.routes) do
      nil ->
        reject("NO_ROUTE_DESTINATION")

      route ->
        number = Numbers.carrier_number(route, e164)

        trunks =
          for id <- route.trunk_ids,
              trunk = ctx.platform.trunks[id],
              trunk.enabled,
              do: {trunk, number}

        # Call admission checks each trunk attempt against the number's destination class.
        meta = %{
          e164: e164,
          class: Numbers.classify(e164, t.rule, ctx.platform),
          emergency: false,
          # Recording rules per route (QPBX.Core.RecordingPolicies).
          route_id: route.id,
          tenant_id: t.tenant.id,
          # The calling extension's announcement to whoever answers (#29).
          announce: ctx[:announce]
        }

        if trunks == [],
          do: reject("NO_ROUTE_DESTINATION"),
          else: trunk_dial(trunks, caller.external, reject("NORMAL_TEMPORARY_FAILURE"), meta)
    end
  end

  # Trunks in order: busy or no answer is final; a carrier failure moves to the next trunk.
  defp trunk_dial([], _cid, last, _meta), do: last

  defp trunk_dial([{trunk, number} | rest], cid, last, meta) do
    shown = if trunk.caller_id_mode == "own_number", do: trunk.default_caller_id, else: cid
    # The name is the number too: never an internal name or login towards a carrier.
    vars = %{
      "sip_h_X-QPBX-Trunk-Edge" => trunk.edge_id,
      # For the SIP trace (QPBX.Telephony.Trace.Collector); Kamailio removes it.
      "sip_h_X-QPBX-Tenant" => meta[:tenant_id],
      "origination_caller_id_number" => shown,
      "origination_caller_id_name" => shown,
      # The carrier's codecs only: otherwise FreeSWITCH offers the one the caller's phone
      # settled on (Opus from a softphone), and a G.711-only carrier answers 488.
      # FreeSWITCH's list form (^^:a:b): a comma would end the variable in the dial string.
      "absolute_codec_string" => "^^:" <> Enum.join(trunk.codecs, ":"),
      # For the CDR of this leg.
      "qpbx_trunk_id" => trunk.id,
      "qpbx_direction" => "outbound",
      "qpbx_callee" => meta.e164
    }

    vars = Map.merge(vars, carrier_from(trunk))

    %{
      op: :dial,
      dial: carrier_leg(vars, trunk, number),
      timeout: 60,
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

  ## From a carrier (QPBX.Telephony.Router.Carrier)

  @doc """
  Second step for calls from carriers, once the DID's tenant snapshot is loaded (`plan/2`
  returned `{:tenant_needed, tenant_id, did, caller}`).
  """
  defdelegate plan_did(did, caller, ctx), to: Carrier

  ## Extensions and their features (QPBX.Telephony.Router.Extensions)

  @doc false
  defdelegate max_hops, to: Extensions
  @doc false
  defdelegate ring_extension(ext, caller, ctx, hops), to: Extensions
  @doc false
  defdelegate outside_meta(numbers, ctx), to: Extensions
  @doc false
  defdelegate device_legs(ext, t), to: Extensions
  @doc false
  defdelegate refresh_device_legs(dial), to: Extensions
  @doc false
  defdelegate outside_leg(number, caller, ctx), to: Extensions

  @doc """
  Click-to-call's first leg: the extension's devices (rung at once) and one of its device
  logins (the parked leg calls as that device). `{:ok, legs, login}` or `{:error, reason}`.
  """
  defdelegate click_legs(t, ext_id), to: Extensions

  @doc "The extension a device belongs to (its number and domain, for the caller's busy lamp)."
  defdelegate caller_extension(t, auth_user), to: Extensions

  ## Helpers (QPBX.Telephony.Router.Helpers)

  @doc false
  defdelegate extension(t, number), to: Helpers
  @doc false
  defdelegate dialable(t, number), to: Helpers
  @doc false
  defdelegate globals(caller), to: Helpers
  @doc false
  defdelegate reject(cause), to: Helpers
  @doc false
  defdelegate voicemail(ext, reason, otherwise), to: Helpers
end
