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
    only: [company: 1, device_extension: 2, outside_caller_id: 2]

  import QPBX.Telephony.Router.Outbound,
    only: [emergency_call: 3, outside_number: 3, to_number: 4]

  alias QPBX.Telephony.Paging
  alias QPBX.Telephony.Router.{Carrier, Extensions, Helpers, Outbound}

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

  ## Calls leaving the company (QPBX.Telephony.Router.Outbound)

  @doc "The emergency route a phone reaches by dialling `raw`, with or without the outside-line prefix (#87)."
  defdelegate emergency_dialled(platform, t, raw), to: Outbound

  @doc "A number dialled without the outside-line prefix: `{number, prefixed?}` (#87)."
  defdelegate without_prefix(t, number), to: Outbound

  @doc "Whether an outside number dialled without the prefix is refused (the company's choice)."
  defdelegate prefix_needed?(t, prefixed), to: Outbound

  @doc "The emergency route of the company's country for a number a phone dialled, or nil."
  defdelegate emergency_route(platform, t, dialed), to: Outbound

  @doc "The bridge string FreeSWITCH dials on its own for an emergency call while Elixir is down."
  defdelegate emergency_dial(platform, company, dialed), to: Outbound

  @doc "The dial rules for a number: `:ok`, `{:pin, rule}` or `{:blocked, rule}`."
  defdelegate allowed(e164, ctx), to: Outbound

  @doc false
  defdelegate outbound(e164, caller, ctx), to: Outbound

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
  defdelegate without_outside(action, legs, caller, next), to: Extensions
  @doc false
  defdelegate device_legs(ext, t), to: Extensions
  @doc false
  defdelegate refresh_device_legs(dial), to: Extensions
  @doc false
  defdelegate device_leg_of(dial, login), to: Extensions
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
