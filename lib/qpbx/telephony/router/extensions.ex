defmodule QPBX.Telephony.Router.Extensions do
  @moduledoc false
  # Ringing an extension and its features (do not disturb, call waiting, forwarding,
  # follow-me), and the legs to its phones. Used through `QPBX.Telephony.Router`.
  import QPBX.Telephony.Router.Helpers
  alias QPBX.Core.Numbers
  alias QPBX.Telephony.{Cache, Destinations, DeviceFamilies, Router}
  alias QPBX.Telephony.Call.Trail

  @max_hops 5

  def max_hops, do: @max_hops

  def ring_extension(_ext, _caller, _ctx, hops) when hops >= @max_hops,
    do: reject("NO_ROUTE_DESTINATION")

  def ring_extension(ext, caller, ctx, hops) do
    # Its call type (4-14): a fax extension takes every call as a fax; a mixed one listens for a
    # fax tone first. No fax box (deleted) or no fax in the plan: an audio extension.
    case {Map.get(ext, :call_type, "audio"), fax_of(ext, caller, ctx, hops)} do
      {"fax", %{op: :fax} = fax} ->
        fax

      {"mixed", %{op: :fax} = fax} ->
        %{op: :fax_detect, fax: fax, otherwise: ring_audio(ext, caller, ctx, hops)}

      _ ->
        ring_audio(ext, caller, ctx, hops)
    end
  end

  defp fax_of(%{fax_box_id: id} = ext, caller, ctx, hops) when is_binary(id),
    do: Destinations.route(%{type: "fax_box", id: id}, caller, ctx, hops, ext.number)

  defp fax_of(_ext, _caller, _ctx, _hops), do: nil

  defp ring_audio(ext, caller, %{tenant: t} = ctx, hops) do
    # Its forwarding and follow-me go out on its behalf: without the caller's announcement, with
    # its own when the call is recorded (`notice`).
    ctx =
      ctx
      |> Map.merge(%{by: ext.id, notice: Map.get(ext, :announce_prompt_id)})
      |> Map.drop([:announce, :asks_pin])

    cond do
      ext.forward_always ->
        forward(ext, :always, caller, ctx, hops + 1, reject("NO_ROUTE_DESTINATION"))

      ext.dnd ->
        ext |> on_busy(caller, ctx, hops) |> unavailable(ext, "dnd")

      not ext.call_waiting and MapSet.member?(ctx.in_use, ext.id) ->
        ext |> on_busy(caller, ctx, hops) |> unavailable(ext, "on_call")

      true ->
        ring_devices(ext, caller, t, ctx, hops)
    end
  end

  @doc """
  Rings the extension's phones now, past its do not disturb, forwarding and call waiting (a
  call back after its emergency call); `otherwise` when it has none or does not answer.
  """
  def ring_now(ext, caller, %{tenant: t}, otherwise) do
    case devices_dial(ext, caller, t) do
      nil ->
        otherwise

      dial ->
        %{
          op: :dial,
          dial: dial,
          timeout: ext.no_answer_seconds,
          ext_id: ext.id,
          ext_number: ext.number,
          domain: t.tenant.sip_domain,
          push: Map.get(ext, :push_wake) && %{ext_id: ext.id, number: ext.number},
          busy: otherwise,
          no_answer: otherwise,
          failed: otherwise
        }
    end
  end

  defp unavailable(action, ext, reason),
    do: Trail.via(action, %{type: "unavailable", number: ext.number, reason: reason})

  defp ring_devices(ext, caller, t, ctx, hops) do
    no_answer = after_no_answer(ext, caller, ctx, hops)

    case devices_dial(ext, caller, t) do
      nil ->
        no_answer

      dial ->
        %{
          op: :dial,
          dial: dial,
          timeout: ext.no_answer_seconds,
          # Answered: the extension is on a call (call waiting off makes it busy); its busy lamp.
          ext_id: ext.id,
          ext_number: ext.number,
          domain: t.tenant.sip_domain,
          # A mobile app to wake first (QPBX.Telephony.PushWake).
          push: Map.get(ext, :push_wake) && %{ext_id: ext.id, number: ext.number},
          busy: on_busy(ext, caller, ctx, hops),
          no_answer: no_answer,
          failed: no_answer
        }
    end
  end

  # Not answered: follow-me numbers, then forward-on-no-answer, then voicemail.
  defp after_no_answer(ext, caller, ctx, hops) do
    final =
      if ext.forward_no_answer,
        do:
          forward(
            ext,
            :no_answer,
            caller,
            ctx,
            hops + 1,
            voicemail(ext, :unavailable, reject("NO_ANSWER"))
          ),
        else: voicemail(ext, :unavailable, reject("NO_ANSWER"))

    if ext.follow_me_enabled and ext.follow_me_numbers != [] do
      case follow_me_legs(ext, caller, ctx) do
        [] ->
          final

        legs ->
          %{
            op: :dial,
            dial: globals(caller) <> Enum.join(legs, ","),
            timeout: ext.no_answer_seconds,
            trunk_call: follow_me_meta(ext, ctx),
            busy: final,
            no_answer: final,
            failed: final
          }
          |> without_outside(legs, caller, final)
      end
    else
      final
    end
  end

  defp on_busy(ext, caller, ctx, hops) do
    if ext.forward_busy,
      do:
        forward(
          ext,
          :busy,
          caller,
          ctx,
          hops + 1,
          voicemail(ext, :busy, reject("USER_BUSY"))
        ),
      else: voicemail(ext, :busy, reject("USER_BUSY"))
  end

  # A forwarding target: an extension (with its own features) or an outside number.
  # `otherwise` when it is not taken (a loop, a dial rule, a target that is gone).
  defp forward(ext, reason, caller, ctx, hops, otherwise) do
    target =
      case reason do
        :always -> ext.forward_always
        :busy -> ext.forward_busy
        :no_answer -> ext.forward_no_answer
      end

    case forward_to(target, caller, ctx, hops) do
      nil ->
        otherwise

      action ->
        # Refused by call admission: the call goes on as if there were no forward.
        action = if action[:trunk_call], do: Map.put(action, :refused, otherwise), else: action

        Trail.via(action, %{
          type: "forward",
          number: ext.number,
          to: target,
          reason: to_string(reason)
        })
    end
  end

  defp forward_to(target, caller, %{tenant: t} = ctx, hops) do
    cond do
      hops >= @max_hops ->
        nil

      ext = extension(t, target) ->
        ring_extension(ext, caller, ctx, hops)

      String.starts_with?(target, "+") ->
        # Out to the carrier: the tenant's number is shown (carriers refuse foreign caller IDs).
        # A forward the dial rules block is not taken: the call goes on as if there were none.
        case Router.outbound(target, %{caller | external: caller.external || first_did(t)}, ctx) do
          %{dial_rule: _} -> nil
          action -> action
        end

      true ->
        nil
    end
  end

  defp devices_dial(ext, caller, t) do
    case device_legs(ext, t) do
      [] -> nil
      legs -> globals(caller) <> Enum.join(legs, ",")
    end
  end

  # shortcut: an outside follow-me number uses the first trunk of its route only (no failover
  # inside a simultaneous ring); chain them if a tenant needs it.

  # Follow-me rings outside numbers too: admission checks the costliest of them (nil: none).
  defp follow_me_meta(ext, %{tenant: t} = ctx),
    do:
      outside_meta(
        for(
          n <- ext.follow_me_numbers,
          is_nil(extension(t, n)),
          String.starts_with?(n, "+"),
          do: n
        ),
        ctx
      )

  # Outside numbers rung at once (follow-me, a ring group): admission checks the costliest.
  def outside_meta([], _ctx), do: nil

  def outside_meta(numbers, %{tenant: t} = ctx) do
    case Enum.filter(numbers, &(Router.allowed(&1, ctx) == :ok)) do
      [] -> nil
      allowed -> costliest(allowed, t, ctx)
    end
  end

  defp costliest(numbers, t, ctx) do
    numbers
    |> Enum.map(
      &%{
        e164: &1,
        class: Numbers.classify(&1, t.rule, ctx.platform),
        emergency: false,
        notice: ctx[:notice]
      }
    )
    |> Enum.max_by(&Enum.find_index(ctx.platform.class_order, fn c -> c == &1.class end))
  end

  defp follow_me_legs(ext, caller, %{tenant: t} = ctx) do
    Enum.flat_map(ext.follow_me_numbers, fn n ->
      case extension(t, n) do
        %{} = other -> device_legs(other, t)
        nil -> outside_leg(n, caller, ctx)
      end
    end)
  end

  # What to do when call admission refuses the outside numbers rung here (minutes used up, no free
  # outbound call): `refused`, the phones alone, else the next step.
  def without_outside(%{trunk_call: nil} = action, _legs, _caller, _next), do: action

  def without_outside(action, legs, caller, next) do
    refused =
      case Enum.reject(legs, &(&1 =~ ",qpbx_class=")) do
        [] -> next
        phones -> %{action | dial: globals(caller) <> Enum.join(phones, ","), trunk_call: nil}
      end

    Map.put(action, :refused, refused)
  end

  def device_legs(ext, t) do
    for d <- ext.devices,
        do:
          device_leg(
            %{"qpbx_callee" => ext.number},
            d.sip_credential.username,
            t.tenant.sip_domain
          )
  end

  @device_leg ~r/\[([^\]]*qpbx_callee=[^\]]*)\]sofia\/qpbx6?\/([^@,\s]+)@([^,\s]+)/

  @doc """
  A dial string's device legs again, for the phones as they are registered now: a mobile app
  woken after the call was planned registers then, and its family and transport decide the
  profile and SRTP.
  """
  def refresh_device_legs(dial) do
    Regex.replace(@device_leg, dial, fn leg, vars, login, domain ->
      # A carrier's leg (it has the trunk) and an AI voice agent's match the pattern too: they
      # stay as planned.
      if String.contains?(vars, ["X-QPBX-Trunk-Edge=", "X-QPBX-Agent="]) do
        leg
      else
        vars
        |> String.split(",")
        |> Map.new(&List.to_tuple(String.split(&1, "=", parts: 2)))
        |> Map.delete("rtp_secure_media_outbound")
        |> device_leg(login, domain)
      end
    end)
  end

  @doc "`{login@domain, leg}` of the device `login` in a dial string, as it is registered now; nil: not in it."
  def device_leg_of(dial, login) do
    Enum.find_value(Regex.scan(@device_leg, refresh_device_legs(dial)), fn [leg, _, user, domain] ->
      if String.downcase(user) == String.downcase(login), do: {"#{user}@#{domain}", leg}
    end)
  end

  # A phone on TLS is offered SRTP (SDES on RTP/AVP); one that answers without it gets plain RTP.
  # The caller's From names the company's SIP domain, not FreeSWITCH's loopback address. Always
  # through Kamailio: the edge the phone is registered on (it holds the phone's connection).
  defp device_leg(vars, login, domain) do
    vars =
      vars
      |> Map.put("sip_invite_domain", domain)
      # Else FreeSWITCH offers the phone the caller's codec only.
      |> Map.put("media_mix_inbound_outbound_codecs", "true")
      |> Map.put("sip_route_uri", edge_uri(DeviceFamilies.edge(login, domain)))

    vars =
      if DeviceFamilies.tls?(login, domain),
        do: Map.put(vars, "rtp_secure_media_outbound", "optional"),
        else: vars

    leg(vars, "sofia/#{DeviceFamilies.profile(login, domain)}/#{login}@#{domain}")
  end

  # An outside number rung with others: through the first trunk of its route.
  def outside_leg(number, caller, %{tenant: t} = ctx) do
    with :ok <- Router.allowed(number, ctx),
         %{} = route <- Numbers.select_route(number, t.routes),
         [id | _] <- route.trunk_ids,
         %{enabled: true} = trunk <- ctx.platform.trunks[id] do
      class = Numbers.classify(number, t.rule, ctx.platform)
      vars = carrier_vars(trunk, caller.external || first_did(t), t.tenant.id, number, class)
      [carrier_leg(vars, trunk, Numbers.carrier_number(route, number))]
    else
      _ -> []
    end
  end

  # Click-to-call's first leg (`QPBX.Telephony.Router.click_legs/2`).
  def click_legs(t, ext_id) do
    case Cache.extension(t, :id, ext_id) do
      nil -> {:error, :not_found}
      %{devices: []} -> {:error, :no_devices}
      ext -> {:ok, Enum.join(device_legs(ext, t), ","), hd(ext.devices).sip_credential.username}
    end
  end

  # The extension a device belongs to (`QPBX.Telephony.Router.caller_extension/2`).
  def caller_extension(nil, _auth_user), do: nil

  def caller_extension(t, auth_user) do
    case device_extension(t, auth_user) do
      nil ->
        nil

      ext ->
        %{
          id: ext.id,
          number: ext.number,
          name: ext.name,
          domain: t.tenant.sip_domain,
          may_listen: Map.get(ext, :may_listen, false)
        }
    end
  end
end
