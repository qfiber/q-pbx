defmodule QPBX.Telephony.Call.Routing do
  @moduledoc """
  Deciding, for the call process (`QPBX.Telephony.Call`): what `Router` says a call (or its
  new destination after a transfer or redirect) should do, and what a finished bridge or a
  REFER tells about the extension it was connected to.
  """
  require Logger

  alias QPBX.Telephony.{Cache, Calls, EmergencyCallbacks, Router, VoiceAgents}
  import QPBX.Telephony.Call.Lamps, only: [lamp: 6]

  @doc "The action for a new call and the tenant it was routed in."
  # A wake-up call answered by its extension (#52): nothing to route.
  def decide(%{wakeup: id} = call) when is_binary(id),
    do: {%{op: :wakeup, id: id}, call.tenant_id}

  # Answered by someone the company had called (Reach): its menu.
  def decide(%{reach: %{}} = call) do
    ctx = Map.put(base_ctx(), :tenant, Cache.tenant(call.tenant_id))
    {QPBX.Telephony.Call.Reach.action(call, ctx), call.tenant_id}
  rescue
    e ->
      Logger.error("call #{call.uuid}: routing failed: #{Exception.message(e)}")
      {%{op: :reject, cause: "NORMAL_TEMPORARY_FAILURE"}, call.tenant_id}
  end

  def decide(call) do
    base = base_ctx()

    case Router.plan(call, Map.put(base, :tenant, Cache.tenant(call.tenant_id))) do
      {:tenant_needed, tid, did, caller} ->
        case Cache.tenant(tid) do
          nil -> {%{op: :reject, cause: "UNALLOCATED_NUMBER"}, nil}
          tenant -> {Router.plan_did(did, caller, carrier_ctx(base, tenant, tid, did)), tid}
        end

      action ->
        {action, call.tenant_id}
    end
  rescue
    e ->
      Logger.error("call #{call.uuid}: routing failed: #{Exception.message(e)}")
      {%{op: :reject, cause: "NORMAL_TEMPORARY_FAILURE"}, call.tenant_id}
  end

  # A call back after one of the company's emergency calls rings its extension first (#57).
  defp carrier_ctx(base, tenant, tid, did) do
    base
    |> Map.put(:tenant, tenant)
    |> Map.put(:callback_ext, EmergencyCallbacks.extension_for(tid, Map.get(did, :number)))
  end

  @doc "The action for a new destination of the same caller."
  def reroute(s, target) do
    Router.transfer(s.call, target, Map.put(base_ctx(), :tenant, Cache.tenant(s.tenant_id)))
  rescue
    e ->
      Logger.error("call #{s.call.uuid}: rerouting failed: #{Exception.message(e)}")
      %{op: :reject, cause: "NORMAL_TEMPORARY_FAILURE"}
  end

  @doc """
  The action for a call transferred to `target` (`e`: its channel parked again). A voice agent's own
  transfer (a REFER, which FreeSWITCH marks on the caller's channel) has its own rules; one made in
  the portal or the API has none to follow.
  """
  def transferred(%{action: %{voice_agent: _}} = s, target, %{"variable_sip_refer_to" => _}) do
    VoiceAgents.transfer(s, target)
  rescue
    e ->
      Logger.error("call #{s.call.uuid}: rerouting failed: #{Exception.message(e)}")
      %{op: :reject, cause: "NORMAL_TEMPORARY_FAILURE"}
  end

  def transferred(s, target, _e), do: reroute(s, target)

  @doc "What routing needs besides the tenant."
  def base_ctx, do: %{platform: Cache.platform(), dids: Cache.dids(), in_use: Calls.in_use()}

  @doc "The extension this call was ringing or connected to is no longer part of it."
  def leave_current(%{action: %{ext_id: ext_id} = a} = s) when is_binary(ext_id) do
    Registry.unregister(QPBX.Telephony.InUse, ext_id)
    lamp(s, a.ext_number, a.domain, s.call.caller, "recipient", "terminated")
  end

  def leave_current(s), do: s

  @doc "Whether the channel was transferred since `seen`."
  # FreeSWITCH appends to transfer_history on every transfer of the channel.
  def transferred?(nil, _seen), do: false
  def transferred?(history, seen), do: history != seen

  @doc """
  The user a 302 redirected to, or nil. Followed only when `action` rang no carrier
  (nor a voice agent): a carrier's redirect would otherwise reach the tenant's extensions and feature codes, and which
  leg of a mixed dial answered 302 is not known, so it ends that dial like any failure.
  """
  def redirect_target(e, action) do
    case e["variable_sip_redirect_contact_user_0"] do
      user when is_binary(user) and user != "" -> if outside_legs?(action), do: nil, else: user
      _ -> nil
    end
  end

  defp outside_legs?(%{dial: dial}) when is_binary(dial),
    do: String.contains?(dial, ["X-QPBX-Trunk-Edge", "X-QPBX-Agent"])

  defp outside_legs?(_action), do: false
end
