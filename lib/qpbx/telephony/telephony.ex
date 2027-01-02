defmodule QPBX.Telephony do
  @moduledoc """
  Public API of the telephony area: call control. FreeSWITCH asks for a dialplan
  (`dialplan_xml/1`, served by the web area at `/internal/freeswitch/dialplan`) and is told to
  park every call; one process per call then drives it over the event socket. See
  `lib/qpbx/telephony/README.md`.
  """
  use Boundary,
    deps: [
      QPBX.Repo,
      QPBX.Core,
      QPBX.Events,
      QPBX.Integrations,
      QPBX.Storage,
      QPBX.Notify,
      QPBX.Fax,
      QPBX.Reach
    ],
    exports: [
      Router,
      Dialplan,
      Cache,
      Calls,
      Usage,
      Fraud,
      Fraud.Settings,
      Fraud.Block,
      Admission,
      Cdr,
      Prompt,
      Recording,
      Wakeup,
      Voicemail.Mailbox,
      Voicemail.Message,
      Voicemail.Greeting
    ]

  alias QPBX.Telephony.{Calls, Dialplan, Media}
  alias QPBX.Telephony.ESL.Connection

  @doc "The dialplan XML for a FreeSWITCH request (park under call control)."
  defdelegate dialplan_xml(params), to: Dialplan, as: :xml

  # Live state (calls, connections, where phones are) is held by the cell's leader (call
  # control); these run there (`QPBX.Core.Leader.run/4`), here on a single server.
  alias QPBX.Core.Leader

  @doc "The media servers: `%{host, draining, connected, channels}` each."
  def media_servers, do: Leader.run(Media, :servers, [])

  @doc """
  Drains a media server (`true`: no new calls, its calls go on) or puts it back (`false`),
  audited; `{:error, :last_active}` for the last one taking calls.
  """
  defdelegate drain_media(host, draining?, actor), to: Media, as: :drain

  @doc "Whether `ip` is one of the media servers this app drives."
  @spec media_server?(String.t()) :: boolean()
  def media_server?(ip), do: ip in Media.hosts()

  @doc "Whether the event socket to every media server is up (health check)."
  def connected?, do: Leader.run(__MODULE__, :connected_here?, [])

  @doc false
  def connected_here?, do: Enum.all?(Media.hosts(), &Connection.connected?/1)

  @doc "FreeSWITCH's version (`1.11.5-...`) on the first media server, or nil when it does not answer."
  @spec freeswitch_version() :: String.t() | nil
  def freeswitch_version, do: Leader.run(__MODULE__, :freeswitch_version_here, [])

  @doc false
  def freeswitch_version_here do
    host = hd(Media.hosts())

    with true <- Connection.connected?(host),
         {:ok, "FreeSWITCH Version " <> rest} <- Connection.api(host, "version") do
      rest |> String.split(" ", parts: 2) |> hd() |> String.trim()
    else
      _ -> nil
    end
  end

  ## Voicemail (tenant admins; see QPBX.Telephony.Voicemail)

  alias QPBX.Telephony.Voicemail
  defdelegate mailbox(scope, ext_id), to: Voicemail
  defdelegate change_mailbox(mailbox, attrs \\ %{}), to: Voicemail
  defdelegate save_mailbox(scope, ext_id, attrs, actor), to: Voicemail
  defdelegate delete_mailbox(scope, ext_id, actor), to: Voicemail
  # The optional `ext_id` limits these to one extension's mailbox (a tenant user's own).
  defdelegate list_voicemails(scope, ext_id \\ nil), to: Voicemail, as: :list_messages
  defdelegate voicemail_audio(scope, id, ext_id \\ nil), to: Voicemail, as: :message_audio
  defdelegate save_voicemail(scope, id, actor, ext_id \\ nil), to: Voicemail, as: :mark_saved

  defdelegate delete_voicemail(scope, id, actor, ext_id \\ nil),
    to: Voicemail,
    as: :delete_message

  defdelegate greetings(scope, ext_id), to: Voicemail

  ## Prompt library (QPBX.Telephony.Prompts)

  defdelegate list_prompts(scope), to: QPBX.Telephony.Prompts, as: :list
  defdelegate upload_prompt(scope, name, audio, actor), to: QPBX.Telephony.Prompts, as: :upload
  defdelegate delete_prompt(scope, id, actor), to: QPBX.Telephony.Prompts, as: :delete
  defdelegate set_hold_music(scope, prompt_id, actor), to: QPBX.Telephony.Prompts

  @doc "A new AI voice agent (`QPBX.Core.VoiceAgent`, #68), its host checked first."
  defdelegate create_voice_agent(scope, attrs, actor), to: QPBX.Telephony.VoiceAgents, as: :create
  @doc "Changes an AI voice agent, a changed host checked first."
  defdelegate update_voice_agent(scope, agent, attrs, actor),
    to: QPBX.Telephony.VoiceAgents,
    as: :update

  @doc """
  Deletes a tenant and its stored files (prompts, voicemail, recordings, faxes): `{:ok,
  tenant, %{files: removed}}`. See `QPBX.Telephony.TenantRemoval`.
  """
  defdelegate delete_tenant(tenant, actor), to: QPBX.Telephony.TenantRemoval, as: :delete
  @doc "The same for a company that is in another cell now, in the one it left."
  defdelegate remove_moved_tenant(tenant), to: QPBX.Telephony.TenantRemoval, as: :remove_moved
  @doc "The keys of all its stored files."
  defdelegate tenant_files(tenant), to: QPBX.Telephony.TenantRemoval, as: :all_keys
  defdelegate prompt_audio(scope, id), to: QPBX.Telephony.Prompts, as: :audio
  defdelegate system_prompts(), to: QPBX.Telephony.Prompts, as: :system
  defdelegate system_prompt?(path), to: QPBX.Telephony.Prompts, as: :system?

  defdelegate system_prompt_file(scope, path), to: QPBX.Telephony.Prompts, as: :system_file

  defdelegate greeting_kinds(), to: Voicemail.Greeting, as: :kinds
  defdelegate put_greeting(scope, ext_id, kind, audio, actor), to: Voicemail
  defdelegate delete_greeting(scope, ext_id, kind, actor), to: Voicemail
  defdelegate voicemail_counts(tenant_id \\ nil), to: Voicemail, as: :counts

  ## Call records (tenant admins; see QPBX.Telephony.Cdrs)

  defdelegate search_cdrs(scope, filters, timezone, opts \\ []),
    to: QPBX.Telephony.Cdrs,
    as: :search

  defdelegate stream_cdrs(scope, filters, timezone, fun), to: QPBX.Telephony.Cdrs, as: :stream
  defdelegate usage_daily(scope, days \\ 31), to: QPBX.Telephony.Cdrs
  defdelegate usage_by_tenant(scope, day), to: QPBX.Telephony.Cdrs
  defdelegate outbound_seconds(tenant_ids, from, to), to: QPBX.Telephony.Cdrs
  defdelegate cdr_directions(), to: QPBX.Telephony.Cdrs, as: :directions

  ## Fraud protection (platform admins)

  alias QPBX.Telephony.Fraud
  defdelegate fraud_settings(), to: Fraud, as: :settings
  defdelegate change_fraud_settings(settings, attrs \\ %{}), to: Fraud, as: :change_settings
  defdelegate update_fraud_settings(attrs, actor), to: Fraud, as: :update_settings
  defdelegate list_fraud_blocks(), to: Fraud, as: :list_blocks
  def lift_fraud_block(id, actor), do: Leader.run(Fraud, :lift, [id, actor])

  @doc "The password FreeSWITCH must send with dialplan requests."
  def curl_password, do: Application.get_env(:qpbx, __MODULE__, [])[:curl_password]

  @doc "A reseller's calls in progress over all its companies here; on the leader."
  @spec reseller_calls(String.t()) :: non_neg_integer()
  def reseller_calls(id), do: QPBX.Telephony.Admission.count({:reseller, id})

  @doc "This cell's shares of resellers' calls at once, by id (nil: the whole limit), from the next call on; on the leader."
  @spec put_call_shares(%{String.t() => non_neg_integer() | nil}) :: :ok
  defdelegate put_call_shares(shares), to: QPBX.Telephony.Cache

  @doc "Whether a call of the reseller's was refused, or a Reach call held back, since it was cleared: its calls at once were full; on the leader."
  @spec reseller_refused?(String.t()) :: boolean()
  defdelegate reseller_refused?(id), to: QPBX.Telephony.Cache

  @spec clear_reseller_refused([String.t()]) :: :ok
  defdelegate clear_reseller_refused(ids), to: QPBX.Telephony.Cache

  @doc "Calls in progress."
  def active_calls, do: Leader.run(Calls, :count, [])

  @doc "A company's calls and faxes on their way, emergency calls aside (`QPBX.Telephony.AtWork`), and the end of its calls."
  @spec at_work(String.t()) :: non_neg_integer()
  def at_work(tenant_id), do: Leader.run(QPBX.Telephony.AtWork, :count, [tenant_id])
  def end_calls(tenant_id), do: Leader.run(QPBX.Telephony.AtWork, :end_calls, [tenant_id])

  @doc "Queues the faxes a company that came from another cell still has to send, in the caller's transaction."
  defdelegate take_up_faxes(tenant_id), to: QPBX.Telephony.AtWork, as: :take_up

  ## Click-to-call and live calls (tenant scope; see QPBX.Telephony.ClickToCall)

  @doc "Rings the extension, then calls `to` from it: `{:ok, call_id}`."
  def originate(scope, extension_id, to, actor),
    do: Leader.run(QPBX.Telephony.ClickToCall, :originate, [scope, extension_id, to, actor])

  def list_live_calls(scope), do: Leader.run(QPBX.Telephony.ClickToCall, :list, [scope])

  @doc "The listening modes: `listen`, `whisper`, `barge`."
  defdelegate listen_modes, to: QPBX.Telephony.Listen, as: :modes

  @doc "Rings the supervisor's extension to listen to an extension's call (#51; `ClickToCall.listen/5`)."
  def listen(scope, extension_id, number, mode, actor),
    do:
      Leader.run(QPBX.Telephony.ClickToCall, :listen, [scope, extension_id, number, mode, actor])

  @doc "The tenant's parked calls: `[%{slot, caller, parker, since}]` (call parking)."
  def parked_calls(%QPBX.Core.Scope{kind: :tenant, tenant_id: tid}),
    do: Leader.run(QPBX.Telephony.Parked, :list, [tid])

  @doc """
  One of the tenant's queues now (the wallboard): `waiting`, `longest_wait_seconds` (0 with none
  waiting), `callers` in their order (`%{call_id, caller, since, ringing}`), `callbacks` waiting
  (#53: `%{id, number, since, requested_at, tried, next_at, calling}`, by when their caller joined)
  and `agents` (`QPBX.Core.list_agents/1`, each with its `state`: `queue_agent_states/0`), in the
  queue's order. Raises when the queue is not the tenant's.
  """
  def queue_live(%QPBX.Core.Scope{kind: :tenant, tenant_id: tid} = scope, id) do
    queue = QPBX.Core.get_queue!(scope, id)
    {callers, calling, states} = Leader.run(QPBX.Telephony.Queues, :live, [queue, tid])
    agents = Map.new(QPBX.Core.list_agents(scope), &{&1.id, &1})
    now = DateTime.utc_now()

    %{
      waiting: length(callers),
      longest_wait_seconds:
        callers |> Enum.map(&max(DateTime.diff(now, &1.since), 0)) |> Enum.max(fn -> 0 end),
      callers: Enum.map(callers, &Map.delete(&1, :callback)),
      callbacks: callbacks(tid, id, MapSet.new(callers, & &1.callback), calling),
      agents:
        for(
          %{extension_id: ext_id} <- queue.members,
          agent = agents[ext_id],
          do: Map.put(agent, :state, states[ext_id])
        )
    }
  end

  # `on_line`: those already called back and waiting for the agent are callers again.
  defp callbacks(tid, queue_id, on_line, calling) do
    for c <- QPBX.Telephony.Callbacks.list(tid, queue_id), c.id not in on_line do
      %{
        id: c.id,
        number: c.callback_number,
        since: c.joined_at,
        requested_at: c.callback_requested_at,
        tried: c.callback_tried,
        next_at: c.callback_next_at,
        calling: c.id in calling
      }
    end
  end

  @doc "The queues' and agents' figures over a range of days (`QPBX.Telephony.QueueReports`)."
  defdelegate queue_report(scope, filters), to: QPBX.Telephony.QueueReports, as: :report

  @doc "The tenant's calls with the outside over a range of days (`QPBX.Telephony.CallReports`)."
  defdelegate call_report(scope, filters), to: QPBX.Telephony.CallReports, as: :report

  defdelegate queue_agent_states(), to: QPBX.Telephony.Queues, as: :agent_states

  ## Conference rooms in progress (tenant scope; QPBX.Telephony.Rooms)

  @doc """
  A room of the tenant as FreeSWITCH has it now: `%{live, locked, recording, members}`, each
  member `%{id, call_id, number, name, moderator, muted, talking, seconds}`. Raises when the
  room is not the tenant's.
  """
  def conference_live(%QPBX.Core.Scope{kind: :tenant} = scope, id) do
    room = QPBX.Core.get_conference!(scope, id)
    Leader.run(QPBX.Telephony.Rooms, :live, [room.id])
  end

  @doc "The controls `conference_action/5` takes."
  defdelegate conference_actions(), to: QPBX.Telephony.Rooms, as: :actions

  @doc """
  A control on a live room of the tenant (audited): `mute`, `unmute`, `kick` with a member's
  id; `lock`, `unlock`; `record`, `stop_recording` (the plan's `recording` feature). `:ok` or
  `{:error, :bad_action | :not_in_plan | :not_live | :no_member | :failed}`.
  """
  def conference_action(%QPBX.Core.Scope{kind: :tenant} = scope, id, action, member, actor) do
    room = QPBX.Core.get_conference!(scope, id)
    member = member_id(member)

    with true <- action in conference_actions() || {:error, :bad_action},
         true <- (action != "record" or recording_feature?(scope)) || {:error, :not_in_plan},
         :ok <- Leader.run(QPBX.Telephony.Rooms, :act, [room.id, action, member]) do
      QPBX.Core.audit(actor, "conference.#{action}", room, %{member: member})
      :ok
    end
  end

  defp member_id(n) when is_integer(n), do: n

  defp member_id(text) when is_binary(text) do
    case Integer.parse(text) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp member_id(_), do: nil

  defp recording_feature?(%{tenant_id: tid}),
    do: QPBX.Core.plan_feature?(QPBX.Core.get_tenant!(tid), "recording")

  def hangup_call(scope, call_id, actor),
    do: Leader.run(QPBX.Telephony.ClickToCall, :hangup, [scope, call_id, actor])

  def transfer_call(scope, call_id, to, actor),
    do: Leader.run(QPBX.Telephony.ClickToCall, :transfer, [scope, call_id, to, actor])

  @doc """
  A call's SIP trace and audio (`QPBX.Telephony.Traces`): the ladder for the scope's view
  (tenant: its side of Q-PBX; platform: everything), or nil.
  """
  defdelegate call_trace(scope, call_uuid), to: QPBX.Telephony.Traces, as: :for_call
  defdelegate call_trace_text(trace, product), to: QPBX.Telephony.Traces, as: :to_text
  defdelegate call_trace_pcap(trace), to: QPBX.Telephony.Traces, as: :to_pcap
  defdelegate leg_audio(leg), to: QPBX.Telephony.Traces, as: :audio

  @doc """
  Sends a fax `QPBX.Fax.submit/4` accepted: its first try is queued (`QPBX.Telephony.FaxSend`);
  later tries follow the fax box's retries.
  """
  defdelegate send_fax(fax_id), to: QPBX.Telephony.FaxSend, as: :queue

  @doc """
  Takes a call a company's own software asks for and places it (`QPBX.Reach.submit/3`'s fields
  and answers; `QPBX.Events.ReachEvent` tells its steps).
  """
  defdelegate reach_call(scope, attrs, actor), to: QPBX.Telephony.ReachDial, as: :submit

  @doc "Kamailio saw a REGISTER of an extension's device `login` (calls waiting for a woken phone dial it)."
  def registration_seen(tenant_id, extension_id, login),
    do: Leader.run(QPBX.Telephony.PushWake, :registration_seen, [tenant_id, extension_id, login])

  @doc """
  Kamailio's report of where a device login is registered from (nil: not registered any more),
  over which transport and on which edge (its address): a phone on IPv6 is then dialled through
  FreeSWITCH's IPv6 profile, one on TLS offered SRTP, and every call to it goes through that
  edge. See `QPBX.Telephony.DeviceFamilies`.
  """
  def device_contact(login, domain, contact, proto, edge \\ nil),
    do: Leader.run(QPBX.Telephony.DeviceFamilies, :contact, [login, domain, contact, proto, edge])

  @doc "Plain-language hints for a call's trace (`QPBX.Telephony.Diagnosis.call/1`)."
  defdelegate call_hints(trace), to: QPBX.Telephony.Diagnosis, as: :call

  @doc "A device's registration history and state, by its login (`QPBX.Telephony.Traces`)."
  defdelegate device_registrations(scope, username), to: QPBX.Telephony.Traces, as: :registrations

  @doc """
  "Try a number": what would happen if an extension (`ext_id`, or nil for the tenant's own
  routing) dialled `dialed` (`QPBX.Telephony.DialCheck`).
  """
  def explain_dial(%QPBX.Core.Scope{kind: :tenant, tenant_id: tid}, ext_id, dialed),
    do: QPBX.Telephony.DialCheck.explain(tid, ext_id, dialed)

  @doc """
  What the incoming call rules would do with `caller` (as typed; empty or "private": no caller
  ID) calling the tenant's number `did_id` (nil: the company's rules) (`QPBX.Telephony.InboundCheck`).
  """
  def explain_inbound(%QPBX.Core.Scope{kind: :tenant, tenant_id: tid}, did_id, caller),
    do: QPBX.Telephony.InboundCheck.explain(tid, did_id, caller)

  defdelegate record_call(scope, call_id, want, actor),
    to: QPBX.Telephony.ClickToCall,
    as: :record

  ## Recordings (QPBX.Telephony.Recordings)

  defdelegate list_recordings(scope, filters \\ %{}), to: QPBX.Telephony.Recordings, as: :list

  ## Wake-up calls (#52, QPBX.Telephony.Wakeups)

  @doc "The company's wake-up calls, earliest time first."
  defdelegate list_wakeups(scope), to: QPBX.Telephony.Wakeups, as: :list

  @doc ~s[Sets or changes an extension's wake-up call (`%{"at" => "07:30", "daily" => bool}`).]
  defdelegate set_wakeup(scope, extension_id, attrs, actor), to: QPBX.Telephony.Wakeups, as: :set

  @doc "Cancels a wake-up call of the company."
  defdelegate cancel_wakeup(scope, id, actor), to: QPBX.Telephony.Wakeups, as: :cancel
  defdelegate recording_directions(), to: QPBX.Telephony.Recordings.Filters, as: :directions
  defdelegate get_recording(scope, id), to: QPBX.Telephony.Recordings, as: :get
  defdelegate recording_audio(scope, id), to: QPBX.Telephony.Recordings, as: :audio
  defdelegate delete_recording(scope, id, actor), to: QPBX.Telephony.Recordings, as: :delete
  defdelegate recordings_for_calls(scope, call_ids), to: QPBX.Telephony.Recordings, as: :for_calls
  defdelegate recording_space(scope), to: QPBX.Telephony.Recordings, as: :space

  defdelegate recording_kept_until(recording, min_days),
    to: QPBX.Telephony.Recordings.Space,
    as: :kept_until

  @doc "The supervision tree of call control (started by the application)."
  def child_spec(_) do
    # The event socket only where FreeSWITCH runs (config `esl: true`, production).
    esl? = Application.get_env(:qpbx, __MODULE__, [])[:esl] == true

    children =
      [
        {Registry, keys: :unique, name: QPBX.Telephony.Registry},
        {Registry, keys: :duplicate, name: QPBX.Telephony.InUse},
        {Registry, keys: :unique, name: QPBX.Telephony.ParkSlots},
        # Calls in each conference room, with the media server it runs on.
        QPBX.Telephony.Rooms,
        # Call admission's concurrency counts (joined by call processes).
        {Registry, keys: :duplicate, name: QPBX.Telephony.Active},
        # Calls waiting for a woken phone to register (QPBX.Telephony.PushWake).
        {Registry, keys: :duplicate, name: QPBX.Telephony.PushWaiters},
        QPBX.Telephony.PushWake,
        QPBX.Telephony.DeviceFamilies,
        QPBX.Telephony.Fraud,
        {DynamicSupervisor, name: QPBX.Telephony.CallSupervisor, strategy: :one_for_one},
        QPBX.Telephony.Cache,
        # Channels by UUID (owned by their media server's connection), connections by host.
        {Registry, keys: :unique, name: QPBX.Telephony.ESL.Channels},
        {Registry, keys: :unique, name: QPBX.Telephony.ESL.Hosts},
        {Registry, keys: :unique, name: QPBX.Telephony.Media.Servers},
        QPBX.Telephony.Media
      ] ++
        if(esl?,
          # Kamailio's SIP messages (siptrace, HEP), for troubleshooting: on every app server
          # (each edge sends to one).
          do: [
            {QPBX.Telephony.Trace.Collector,
             Application.get_env(:qpbx, QPBX.Telephony.Trace.Collector, [])}
          ],
          else: []
        )

    %{
      id: __MODULE__,
      type: :supervisor,
      start:
        {Supervisor, :start_link,
         [children, [strategy: :one_for_one, name: QPBX.Telephony.Supervisor]]}
    }
  end

  @doc """
  Call control, run once per cell by `QPBX.Core.Leader` (the application starts it): the event
  socket to every media server and SFTP to those on other servers, the media servers' table,
  the CDR import. Nothing where FreeSWITCH does not run (config `esl: true`, production).
  """
  @spec control_children() :: [Supervisor.child_spec() | {module(), term()} | module()]
  def control_children do
    if Application.get_env(:qpbx, __MODULE__, [])[:esl] == true,
      # Before the event sockets, which tell it when they connect.
      do:
        [QPBX.Telephony.EmergencyFallback | media_children()] ++
          [
            Supervisor.child_spec({Task, &sync_media/0}, id: :media_sync),
            QPBX.Telephony.CdrImporter,
            {QPBX.Telephony.LeaderQueue, {:fax, 2}},
            {QPBX.Telephony.LeaderQueue, {:reach, QPBX.Telephony.ReachPlacer.dialling()}},
            QPBX.Telephony.ReachPlacer,
            QPBX.Telephony.Queues,
            {Task.Supervisor, name: QPBX.Telephony.Callbacks.Turns},
            QPBX.Telephony.Callbacks.Scheduler,
            QPBX.Telephony.Wakeups.Scheduler
          ],
      else: []
  end

  # The media servers' table (Kamailio's dispatcher) equal to the configuration, once the
  # database answers.
  defp sync_media do
    QPBX.Telephony.Media.sync()
  rescue
    e ->
      require Logger
      Logger.warning("media servers not synced (#{Exception.message(e)}); again in 10 s")
      Process.sleep(10_000)
      sync_media()
  end

  # An event socket connection to every media server; SFTP to those that are not this one.
  defp media_children do
    hosts = Media.hosts()
    Enum.map(hosts, &{Connection, &1}) ++ for(h <- hosts, !Media.local?(h), do: {Media.Sftp, h})
  end
end
