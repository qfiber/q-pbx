defmodule QPBX.Telephony.ESL.Connection do
  @moduledoc """
  The event socket connection to one media server's FreeSWITCH (inbound mode, port 8021), one
  per server in `QPBX.Telephony.Media.hosts/0`. Authenticates, subscribes to channel events and
  hands each event to `QPBX.Telephony.Calls`. Commands are answered in the order sent, so callers
  wait in a queue. Reconnects with backoff; while it is down, parked calls end on their park
  timeout.

  Every channel it reports is registered under its UUID (`QPBX.Telephony.ESL.Channels`, owned by
  this connection, so a lost server's channels go with it): a command names a channel or a server
  (`target`) and goes to the connection that holds it. Before a command for a channel on another
  server runs, the files in the media folder it names are copied there (`QPBX.Telephony.Media`).
  """
  use GenServer
  require Logger
  alias QPBX.Telephony.{Calls, FsValue, Media}
  alias QPBX.Telephony.ESL.Frame

  # CHANNEL_PROGRESS(_MEDIA): the far end rings (call.ringing).
  # DTMF: a key pressed by a caller waiting in a queue (CallbackFlow); never logged.
  # CUSTOM qpbx::record: *1 pressed during a call that records on demand (Call.Recorder);
  # conference::maintenance: conference rooms (QPBX.Telephony.Rooms).
  @events ~w(CHANNEL_PARK CHANNEL_ANSWER CHANNEL_BRIDGE CHANNEL_UNBRIDGE CHANNEL_EXECUTE_COMPLETE
             CHANNEL_HANGUP_COMPLETE CHANNEL_PROGRESS CHANNEL_PROGRESS_MEDIA BACKGROUND_JOB
             DTMF CUSTOM qpbx::record conference::maintenance)
  @timeout 5_000

  @channels QPBX.Telephony.ESL.Channels
  @hosts QPBX.Telephony.ESL.Hosts

  def child_spec(host), do: %{id: {__MODULE__, host}, start: {__MODULE__, :start_link, [host]}}

  def start_link(host),
    do: GenServer.start_link(__MODULE__, host, name: {:via, Registry, {@hosts, host}})

  @typedoc "A channel's UUID or a media server's host."
  @type target :: String.t()

  @doc "Runs an API command on `target`; `{:ok, body}` or `{:error, reason}`."
  @spec api(target(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def api(target, command), do: call(target, command, {:send, Frame.command("api " <> command)})

  @doc "Starts an API command in the background (`{:ok, \"+OK Job-UUID: ...\"}`); FreeSWITCH reports its result as BACKGROUND_JOB."
  @spec bgapi(target(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def bgapi(target, command),
    do: call(target, command, {:send, Frame.command("bgapi " <> command)})

  @doc "The media server holding channel `uuid`, or nil."
  @spec host_of(String.t()) :: String.t() | nil
  def host_of(uuid) do
    case Registry.lookup(@channels, uuid) do
      [{_pid, host}] -> host
      [] -> nil
    end
  end

  @doc "How many channels each connected media server has (`%{host => n}`)."
  @spec loads() :: %{String.t() => non_neg_integer()}
  def loads do
    counts = @channels |> Registry.select([{{:_, :_, :"$1"}, [], [:"$1"]}]) |> Enum.frequencies()
    for host <- Media.hosts(), connected?(host), into: %{}, do: {host, counts[host] || 0}
  end

  @doc "Runs a dialplan application on a channel (async); the result arrives as CHANNEL_EXECUTE_COMPLETE with Application-UUID = `event_uuid`."
  def execute(uuid, app, arg, event_uuid, opts \\ []) do
    # `lock: true` (FreeSWITCH event-lock): this application waits for the ones sent before it
    # to finish. Needed for every fixed sequence (prompt then hangup, greeting then recording):
    # without it the next one starts inside the running one. Stopping a running one (a recording,
    # hold music while parked) goes through the API (uuid_break), which the lock does not hold.
    headers =
      [
        {"call-command", "execute"},
        {"execute-app-name", app},
        {"Event-UUID", event_uuid}
      ] ++ if(opts[:lock], do: [{"event-lock", "true"}], else: [])

    # The argument goes as a body: no length or character limits of a header line.
    arg = arg || ""

    call(
      uuid,
      arg,
      {:send,
       [
         "sendmsg ",
         uuid,
         "\n",
         Enum.map(headers, fn {k, v} -> [k, ": ", v, "\n"] end),
         "content-type: text/plain\ncontent-length: ",
         Integer.to_string(byte_size(arg)),
         "\n\n",
         arg
       ]}
    )
  end

  @doc "Hangs up a channel with a cause."
  def hangup(uuid, cause),
    do:
      call(
        uuid,
        "",
        {:send,
         Frame.command("sendmsg " <> uuid, [{"call-command", "hangup"}, {"hangup-cause", cause}])}
      )

  @doc "Whether the connection to media server `host` is up."
  def connected?(host) do
    case Registry.lookup(@hosts, host) do
      [{pid, _}] -> GenServer.call(pid, :connected?)
      [] -> false
    end
  catch
    :exit, _ -> false
  end

  # A channel goes to its server's connection; a host to its own; an unknown channel on a
  # single media server to that one (a channel is known once it has sent an event).
  defp call(target, text, msg) do
    with {:ok, pid, host} <- resolve(target),
         :ok <- Media.push_refs(host, text) do
      GenServer.call(pid, msg, @timeout + 1_000)
    end
  catch
    :exit, reason -> {:error, {:esl, reason}}
  end

  defp resolve(target) do
    case {Registry.lookup(@channels, target), Registry.lookup(@hosts, target), Media.hosts()} do
      {[{pid, host}], _, _} -> {:ok, pid, host}
      {[], [{pid, _}], _} -> {:ok, pid, target}
      {[], [], [only]} -> resolve_host(only)
      _ -> {:error, :unknown_channel}
    end
  end

  defp resolve_host(host) do
    case Registry.lookup(@hosts, host) do
      [{pid, _}] -> {:ok, pid, host}
      [] -> {:error, :not_connected}
    end
  end

  ## Server

  @impl true
  def init(host) do
    send(self(), :connect)

    {:ok,
     %{
       sock: nil,
       buffer: "",
       waiting: :queue.new(),
       stage: :down,
       backoff: 500,
       host: host,
       lost: nil
     }}
  end

  @impl true
  def handle_call(:connected?, _from, s), do: {:reply, s.stage == :ready, s}

  def handle_call({:send, _}, _from, %{stage: stage} = s) when stage != :ready,
    do: {:reply, {:error, :not_connected}, s}

  def handle_call({:send, data}, from, s) do
    case :gen_tcp.send(s.sock, data) do
      :ok -> {:noreply, %{s | waiting: :queue.in(from, s.waiting)}}
      {:error, e} -> {:reply, {:error, e}, s}
    end
  end

  @impl true
  def handle_info(:connect, s) do
    cfg = Application.get_env(:qpbx, QPBX.Telephony, [])

    case :gen_tcp.connect(
           String.to_charlist(s.host),
           cfg[:esl_port] || 8021,
           [:binary, active: true, packet: :raw],
           @timeout
         ) do
      {:ok, sock} ->
        {:noreply, %{s | sock: sock, stage: :auth, buffer: ""}}

      {:error, reason} ->
        Logger.warning(
          "freeswitch #{s.host}: event socket connect failed (#{inspect(reason)}), retrying"
        )

        {:noreply, retry(s)}
    end
  end

  def handle_info({:tcp, _sock, data}, s) do
    {frames, rest} = Frame.parse(s.buffer <> data)
    {:noreply, Enum.reduce(frames, %{s | buffer: rest}, &frame/2)}
  end

  # Down too long: its calls are over (a server back later has lost them anyway).
  def handle_info({:lost, ref}, %{lost: ref} = s) do
    if s.stage != :ready, do: Enum.each(channels(), &lost(&1, s.host))
    {:noreply, %{s | lost: nil}}
  end

  def handle_info({:lost, _ref}, s), do: {:noreply, s}

  # Back: the channels FreeSWITCH no longer has ended while the socket was down.
  def handle_info({:alive, uuids}, s) do
    for uuid <- channels(), uuid not in uuids, do: lost(uuid, s.host)
    {:noreply, s}
  end

  def handle_info({:tcp_closed, _}, s), do: {:noreply, down(s, :closed)}
  def handle_info({:tcp_error, _, reason}, s), do: {:noreply, down(s, reason)}

  defp frame(%{headers: %{"Content-Type" => "auth/request"}}, s) do
    password = Application.get_env(:qpbx, QPBX.Telephony, [])[:esl_password] || "ClueCon"
    :ok = :gen_tcp.send(s.sock, Frame.command("auth " <> password))
    %{s | stage: :authenticating}
  end

  defp frame(
         %{headers: %{"Content-Type" => "command/reply", "Reply-Text" => reply}},
         %{stage: :authenticating} = s
       ) do
    if String.starts_with?(reply, "+OK") do
      :ok = :gen_tcp.send(s.sock, Frame.command("event json " <> Enum.join(@events, " ")))
      %{s | stage: :subscribing}
    else
      Logger.error("freeswitch: event socket refused the password")
      down(s, :auth_failed)
    end
  end

  defp frame(%{headers: %{"Content-Type" => "command/reply"}}, %{stage: :subscribing} = s) do
    Logger.info("freeswitch #{s.host}: event socket connected")
    if channels() != [], do: check_alive(s.host)
    QPBX.Telephony.EmergencyFallback.connected(s.host)
    %{s | stage: :ready, backoff: 500, lost: nil}
  end

  defp frame(%{headers: %{"Content-Type" => "text/event-json"}, body: event}, s)
       when is_map(event) do
    event = Map.put(event, "QPBX-Media-Host", s.host)
    track(event, s.host)
    Calls.dispatch(event)
    if event["Event-Name"] == "CHANNEL_HANGUP_COMPLETE", do: forget(event["Unique-ID"], s.host)
    s
  end

  defp frame(%{headers: %{"Content-Type" => type} = h, body: body}, s)
       when type in ["command/reply", "api/response"] do
    reply = if type == "api/response", do: body || "", else: h["Reply-Text"] || ""

    case :queue.out(s.waiting) do
      {{:value, from}, rest} ->
        GenServer.reply(
          from,
          if(String.starts_with?(reply, "-ERR"), do: {:error, reply}, else: {:ok, reply})
        )

        %{s | waiting: rest}

      {:empty, _} ->
        s
    end
  end

  defp frame(%{headers: %{"Content-Type" => "text/disconnect-notice"}}, s),
    do: down(s, :disconnect_notice)

  defp frame(_other, s), do: s

  # Already registered by an earlier event: nothing to do.
  defp track(%{"Unique-ID" => uuid}, host) when is_binary(uuid),
    do: Registry.register(@channels, uuid, host)

  defp track(_event, _host), do: :ok

  defp forget(uuid, host) when is_binary(uuid) do
    Registry.unregister(@channels, uuid)
    Media.channel_ended(host)
  end

  defp forget(_uuid, _host), do: :ok

  defp down(s, reason) do
    if s.sock, do: :gen_tcp.close(s.sock)
    Logger.warning("freeswitch #{s.host}: event socket down (#{inspect(reason)})")
    for from <- :queue.to_list(s.waiting), do: GenServer.reply(from, {:error, :disconnected})
    # Its channels stay ours until it is back (those it still has go on) or until it has been
    # down for long (their calls end).
    lost = s.lost || timer()
    retry(%{s | sock: nil, stage: :down, waiting: :queue.new(), buffer: "", lost: lost})
  end

  defp timer do
    ref = make_ref()
    ms = Application.get_env(:qpbx, QPBX.Telephony, [])[:esl_lost_ms] || 30_000
    Process.send_after(self(), {:lost, ref}, ms)
    ref
  end

  defp channels, do: Registry.keys(@channels, self())

  # Asked from another process: the connection answers its own API calls.
  defp check_alive(host) do
    me = self()

    Task.start(fn ->
      with {:ok, json} <- api(host, "show channels as json"),
           {:ok, %{} = list} <- FsValue.json(json) do
        send(me, {:alive, for(%{"uuid" => u} <- list["rows"] || [], do: u)})
      end
    end)
  end

  # A channel lost with its media server: its call process hears a hangup, as from FreeSWITCH.
  defp lost(uuid, host) do
    Logger.warning("freeswitch #{host}: channel #{uuid} lost with the event socket")

    Calls.dispatch(%{
      "Event-Name" => "CHANNEL_HANGUP_COMPLETE",
      "Unique-ID" => uuid,
      "Hangup-Cause" => "NETWORK_OUT_OF_ORDER",
      "variable_hangup_cause" => "NETWORK_OUT_OF_ORDER",
      "QPBX-Media-Host" => host
    })

    forget(uuid, host)
  end

  defp retry(s) do
    Process.send_after(self(), :connect, s.backoff)
    %{s | backoff: min(s.backoff * 2, 10_000)}
  end
end
