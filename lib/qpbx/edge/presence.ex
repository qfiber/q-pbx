defmodule QPBX.Edge.Presence do
  @moduledoc """
  Feeds Kamailio's presence server, which answers the phones' subscriptions (busy lamps,
  presence, voicemail lights): every `CallState` becomes a `dialog` update, sent as JSON to
  Kamailio's localhost-only `/presence` endpoint (`pua_json`). Voicemail lights: every
  `VoicemailChanged` at once, and every extension's counts (`QPBX.Telephony.voicemail_counts/1`)
  at start, every 5 minutes and when a tenant's extensions change (once for a burst of changes:
  an import of 2,000 extensions is one round, not 2,000). Queue agents' lamps
  (`QPBX.Core.agent_lamps/1`: logged in, paused) likewise: a tenant's when one of its agents
  changes status or its queues, extensions or feature codes change, and all in the rounds. Kamailio
  keeps presence state in memory, so every minute this checks Kamailio's start time: after a restart (or a failed round) it republishes
  at once.
  """
  use GenServer
  require Logger
  alias QPBX.Edge
  alias QPBX.Events
  alias QPBX.Events.{AgentStatusChanged, CallState, ConfigChanged, VoicemailChanged}

  @mwi_every_ms 5 * 60_000
  @check_every_ms 60_000
  @settle_ms 2_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_) do
    Events.subscribe(AgentStatusChanged)
    Events.subscribe(CallState)
    Events.subscribe(ConfigChanged)
    Events.subscribe(VoicemailChanged)
    Process.send_after(self(), :mwi, 2_000)
    Process.send_after(self(), :check, @check_every_ms)
    {:ok, %{up_since: nil, failed: false, pending: MapSet.new()}}
  end

  @impl true
  def handle_info({:event, %CallState{} = e}, s) do
    send_json(dialog(e))
    {:noreply, s}
  end

  def handle_info({:event, %ConfigChanged{kind: "extensions", tenant_id: tid}}, s) do
    {:noreply, s |> settle(tid, {:mwi, tid}) |> settle({:agents, tid}, {:agents, tid})}
  end

  def handle_info({:event, %ConfigChanged{kind: kind, tenant_id: tid}}, s)
      when kind in ~w(queues feature_codes) and is_binary(tid),
      do: {:noreply, settle(s, {:agents, tid}, {:agents, tid})}

  def handle_info({:event, %ConfigChanged{}}, s), do: {:noreply, s}

  def handle_info({:event, %VoicemailChanged{} = e}, s) do
    case List.keyfind(QPBX.Core.extension_addresses(e.tenant_id), e.extension_id, 0) do
      {_id, number, domain} -> send_json(mwi(number, domain, e.new, e.saved))
      nil -> :ok
    end

    {:noreply, s}
  end

  def handle_info({:event, %AgentStatusChanged{tenant_id: tid}}, s) do
    publish_agents([tid])
    {:noreply, s}
  end

  def handle_info({:agents, tid} = key, s) do
    publish_agents([tid])
    {:noreply, %{s | pending: MapSet.delete(s.pending, key)}}
  end

  def handle_info({:mwi, tid}, s) do
    publish_mwi(tid)
    {:noreply, %{s | pending: MapSet.delete(s.pending, tid)}}
  end

  def handle_info(:mwi, s) do
    Process.send_after(self(), :mwi, @mwi_every_ms)
    {:noreply, %{s | failed: publish_all() != :ok}}
  end

  # Kamailio restarted (its start time moved) or the last round failed: publish again now.
  def handle_info(:check, s) do
    Process.send_after(self(), :check, @check_every_ms)

    case Edge.rpc("core.uptime") do
      {:ok, %{"up_since" => since}} when since != s.up_since or s.failed ->
        if s.up_since,
          do: Logger.info("presence: Kamailio restarted or a round failed; republishing")

        {:noreply, %{s | up_since: since, failed: publish_all() != :ok}}

      _ ->
        {:noreply, s}
    end
  end

  @doc "The `pua_json` dialog update for a call state (the presentity is the extension)."
  def dialog(%CallState{} = e) do
    peer = e.peer || e.extension

    %{
      "Event-Name" => "update",
      "Event-Package" => "dialog",
      "From" => "sip:#{e.extension}@#{e.domain}",
      "From-User" => e.extension,
      "From-Realm" => e.domain,
      "To" => "sip:#{peer}@#{e.domain}",
      "To-User" => peer,
      "To-Realm" => e.domain,
      "Call-ID" => e.call_id,
      "State" => e.state,
      "Direction" => e.direction,
      "Expires" => if(e.state == "terminated", do: "1", else: "3600")
    }
  end

  @doc """
  The `pua_json` dialog update for a queue agent's lamp. It expires in 10 minutes, renewed by the
  rounds: a lamp whose agent left the queues, or whose code changed, goes off by itself.
  """
  def agent_lamp({name, domain, on?}) do
    uri = "sip:#{name}@#{domain}"

    %{
      "Event-Name" => "update",
      "Event-Package" => "dialog",
      "From" => uri,
      "From-User" => name,
      "From-Realm" => domain,
      "To" => uri,
      "To-User" => name,
      "To-Realm" => domain,
      "Call-ID" => "agent-#{name}@#{domain}",
      "State" => if(on?, do: "confirmed", else: "terminated"),
      "Direction" => "recipient",
      "Expires" => if(on?, do: "600", else: "1")
    }
  end

  @doc "The `pua_json` message-summary update for an extension."
  def mwi(number, domain, new \\ 0, saved \\ 0) do
    account = "sip:#{number}@#{domain}"

    %{
      "Event-Name" => "update",
      "Event-Package" => "message-summary",
      "From" => account,
      "From-User" => number,
      "From-Realm" => domain,
      "Call-ID" => "mwi-#{number}@#{domain}",
      "Messages-Waiting" => if(new > 0, do: "yes", else: "no"),
      "Messages-New" => to_string(new),
      "Messages-Saved" => to_string(saved),
      "Messages-Urgent" => "0",
      "Messages-Urgent-Saved" => "0",
      "Message-Account" => account,
      "Expires" => "3600"
    }
  end

  # One round for a burst of changes: `message` comes once, after they settle.
  defp settle(s, key, message) do
    if MapSet.member?(s.pending, key) do
      s
    else
      Process.send_after(self(), message, @settle_ms)
      %{s | pending: MapSet.put(s.pending, key)}
    end
  end

  defp publish_all do
    results = [publish_mwi(nil), publish_agents(:all)]
    if Enum.all?(results, &(&1 == :ok)), do: :ok, else: :error
  end

  defp publish_agents(tenant_ids) do
    if url() do
      ids = if tenant_ids == :all, do: QPBX.Core.agent_tenant_ids(), else: tenant_ids
      lamps = Enum.flat_map(ids, &QPBX.Core.agent_lamps/1)
      results = for lamp <- lamps, do: send_json(agent_lamp(lamp))
      if Enum.all?(results, &(&1 == :ok)), do: :ok, else: :error
    else
      :ok
    end
  rescue
    e ->
      Logger.warning("presence: agent lamps not published: #{Exception.message(e)}")
      :error
  end

  defp publish_mwi(tenant_id) do
    if url() do
      counts = QPBX.Telephony.voicemail_counts(tenant_id)

      results =
        for {id, number, domain} <- QPBX.Core.extension_addresses(tenant_id) do
          {new, saved} = Map.get(counts, id, {0, 0})
          send_json(mwi(number, domain, new, saved))
        end

      if Enum.all?(results, &(&1 == :ok)), do: :ok, else: :error
    else
      :ok
    end
  rescue
    e ->
      Logger.warning("presence: voicemail lights not published: #{Exception.message(e)}")
      :error
  end

  # To every edge: each holds the subscriptions of its own phones.
  defp send_json(body) do
    results = for url <- Edge.urls(), do: send_json(presence_url(url), body)
    if Enum.all?(results, &(&1 == :ok)), do: :ok, else: :error
  end

  defp send_json(url, body) do
    case Req.post(
           [url: url, json: body, receive_timeout: 2_000, retry: false] ++
             (Edge.config()[:req_options] || [])
         ) do
      {:ok, %{status: 200}} ->
        :ok

      other ->
        Logger.warning("presence: Kamailio refused an update: #{inspect(other)}")
        :error
    end
  end

  defp url, do: Edge.config()[:jsonrpc_url]
  defp presence_url(rpc), do: String.replace(rpc, ~r{/RPC$}, "/presence")
end
