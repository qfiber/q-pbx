defmodule QPBX.Telephony.VoiceAgents do
  @moduledoc """
  Calls to AI voice agents (`QPBX.Core.VoiceAgent`, #68): an outside service a company chose,
  called over SIP. Its address is the company's to type, so it is treated like a webhook's:

    * saving one (`create/3`, `update/4`) and every call (`dial/2`) resolve its host and refuse an
      inside address; the call goes to the address checked, not to the name again;
    * with TLS the app first connects to it and checks its certificate for the host's name, so no
      call is sent to a server that is not it; Kamailio checks the certificate again on every
      answer (`route[AGENT_REPLY]`) and keeps the whole call on that address;
    * it may send its caller on (a REFER) only to the company's extensions, ring groups and queues
      (`transfer/2`), never outside: else whoever talks to it could make it place calls.

  FreeSWITCH answers the agent's login challenge itself; the password never reaches Kamailio.
  """
  require Logger
  alias QPBX.{Core, Integrations}
  alias QPBX.Core.VoiceAgent
  alias QPBX.Telephony.{Cache, Router}
  alias QPBX.Telephony.Call.{Routing, Steps, Trail}
  alias QPBX.Telephony.ESL.Connection
  alias QPBX.Telephony.Router.Helpers

  # What such services take; the agent picks.
  @codecs "^^:G722:PCMA:PCMU"

  @doc "As `QPBX.Core.create_voice_agent/3`, its host checked first (it resolves, to public addresses only)."
  def create(scope, attrs, actor) do
    with :ok <- check_host(%VoiceAgent{tenant_id: scope.tenant_id}, attrs),
         do: Core.create_voice_agent(scope, attrs, actor)
  end

  @doc "As `QPBX.Core.update_voice_agent/4`, a changed host checked first."
  def update(scope, agent, attrs, actor) do
    with :ok <- check_host(agent, attrs),
         do: Core.update_voice_agent(scope, agent, attrs, actor)
  end

  defp check_host(agent, attrs) do
    case agent |> Core.change_voice_agent(attrs) |> Integrations.validate_host(:host) do
      %{valid?: true} -> :ok
      cs -> {:error, Map.put(cs, :action, :validate)}
    end
  end

  @doc """
  The call process's step for a `:voice_agent` action: its address checked, then dialled; not
  reachable, the call goes to its fallback and the record says why.
  """
  def run(%{agent: agent} = a, s) do
    s = Trail.add(s, %{type: "voice_agent", id: agent.id, name: agent.name})

    case dial(a, s.call) do
      {:ok, action} ->
        # What a caller it answered hears later, while its transfer rings.
        tone = "transfer_ringback=#{Steps.ring_tone(s)}"
        Connection.execute(s.call.uuid, "set", tone, Ecto.UUID.generate())
        Steps.dial(action, s)

      {:error, reason} ->
        Logger.warning("call #{s.call.uuid}: voice agent #{agent.host}: #{inspect(reason)}")
        note = "#{agent.name} not reachable: #{inspect(reason)}"
        Steps.run(%{op: :note, note: note, next: a.next}, s)
    end
  end

  @doc """
  The dial for a `:voice_agent` action (`QPBX.Telephony.Destinations`), its address checked now:
  `{:ok, action}` or `{:error, reason}`. Takes up to a few seconds (DNS, the TLS connection).
  """
  @spec dial(map, map) :: {:ok, map} | {:error, term}
  def dial(%{agent: agent, next: next} = action, call) do
    with {:ok, ip} <- address(agent) do
      {:ok,
       %{
         op: :dial,
         dial: Helpers.leg(vars(action, ip, call), "sofia/qpbx/#{uri(agent)}"),
         timeout: agent.answer_seconds,
         voice_agent: agent.name,
         agent: agent,
         busy: next,
         no_answer: next,
         failed: next
       }}
    end
  end

  @doc """
  What goes before a dial's string so that FreeSWITCH can answer the agent's login challenge (""
  for any other dial). FreeSWITCH logs every dial and keeps it in the call's record: variables in
  a leading `%[...]` are taken out before that, and last only as long as the dial. They reach the
  agent's leg as exports, next to the call's own.
  """
  @spec login(map) :: String.t()
  def login(%{agent: %VoiceAgent{username: user, password: password}})
      when is_binary(user) and is_binary(password) do
    # The separator is a character neither can hold (`VoiceAgent`).
    Enum.join(
      [
        "%",
        "[export_vars=${export_vars},sip_auth_username,sip_auth_password",
        "sip_auth_username=#{user}",
        "sip_auth_password=#{password}]"
      ],
      <<1>>
    )
  end

  def login(_action), do: ""

  defp address(%{host: host} = agent) do
    with {:ok, ip} when tuple_size(ip) == 4 <- Integrations.resolve_public(host),
         :ok <- certificate(agent, ip) do
      {:ok, ip}
    else
      {:ok, _ipv6} -> {:error, :no_ipv4_address}
      error -> error
    end
  end

  defp certificate(%{transport: "tls"} = agent, ip),
    do: Integrations.check_tls(agent.host, ip, VoiceAgent.port(agent))

  defp certificate(_agent, _ip), do: :ok

  defp uri(%{port: nil} = a), do: "#{a.sip_user}@#{a.host}"
  defp uri(a), do: "#{a.sip_user}@#{a.host}:#{a.port}"

  defp vars(%{agent: a, caller: caller, called: called}, ip, call) do
    number = caller_number(caller)

    Map.merge(Helpers.own_host(false), %{
      "sip_route_uri" => Helpers.edge_uri(nil),
      # For Kamailio, which removes it: where to send the call and whose certificate to expect.
      "sip_h_X-QPBX-Agent" =>
        Enum.join([a.transport, :inet.ntoa(ip), VoiceAgent.port(a), a.host], ";"),
      "sip_h_X-QPBX-Tenant" => a.tenant_id,
      # For the agent: the number called and the call's id (the one in Q-PBX's records and API).
      "sip_h_X-Called-Number" => called || call.destination,
      "sip_h_X-Call-ID" => call.uuid,
      "origination_caller_id_number" => number,
      "origination_caller_id_name" => number,
      "absolute_codec_string" => @codecs,
      "rtp_secure_media" => if(a.srtp, do: "mandatory"),
      # A redirect (302) ends the leg instead of being followed.
      "outbound_redirect_fatal" => "true",
      # For the call's path and the record of this leg.
      "qpbx_callee" => a.name
    })
  end

  # A hidden number stays hidden from an outside service.
  defp caller_number(%{inbound: :private}), do: "anonymous"
  defp caller_number(%{inbound: e164}) when is_binary(e164), do: e164
  defp caller_number(%{number: number}), do: number

  @doc """
  The action after the agent on the call sent its caller on to `target`: that extension, ring
  group or queue, or for anything else the agent's fallback.
  """
  def transfer(%{action: %{voice_agent: name, no_answer: fallback}} = s, target) do
    ctx = Map.put(Routing.base_ctx(), :tenant, Cache.tenant(s.tenant_id))

    case Router.agent_transfer(s.call, target, ctx) do
      nil ->
        note = "#{name} may not transfer to #{String.slice(target, 0, 40)}"
        Logger.warning("call #{s.call.uuid}: voice agent #{note}")
        %{op: :note, note: note, next: fallback}

      action ->
        action
    end
  end
end
