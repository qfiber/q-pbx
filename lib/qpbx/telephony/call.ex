defmodule QPBX.Telephony.Call do
  @moduledoc """
  One call: started when FreeSWITCH parks it, asks `Router` what to do, and walks the action
  tree over the event socket (bridge, then the busy / no answer / failed branch). Follows a
  transfer (FreeSWITCH re-parks the channel with a new destination after a REFER) and a 302
  redirect from a phone (up to 3 times; never from a carrier) by routing the new destination
  with the same caller. Ends when the channel hangs up. A crash here ends this call only.
  """
  use GenServer, restart: :temporary

  require Logger

  alias QPBX.Telephony.Call.{Channel, Events, Reach, Recorder, Trail}
  alias QPBX.Telephony.{Calls, Cdrs, Parked, PushJoin, PushWake, Router}
  alias QPBX.Telephony.ESL.Connection
  import QPBX.Telephony.Call.Lamps, only: [lamp: 6]
  import QPBX.Telephony.Call.Limits, only: [admit_call: 4, safe_tenant: 1]
  import QPBX.Telephony.Call.Routing, only: [decide: 1, leave_current: 1]
  import QPBX.Telephony.Call.Steps, only: [run: 2]

  def start_link(event),
    do: GenServer.start_link(__MODULE__, event, name: Calls.via(event["Unique-ID"]))

  @impl true
  def init(event) do
    reach = Reach.from_event(event)
    destination = event["variable_qpbx_destination"] || event["Caller-Destination-Number"] || ""

    call = %{
      uuid: event["Unique-ID"],
      # The media server it runs on (`QPBX.Telephony.ESL.Connection` adds it to every event).
      media: event["QPBX-Media-Host"],
      # Kamailio's tags on a call from outside; qpbx_* variables on a leg Q-PBX originated
      # (click-to-call), which no SIP request can set.
      source: source(event["variable_sip_h_X-QPBX-Source"] || event["variable_qpbx_source"]),
      tenant_id: event["variable_sip_h_X-QPBX-Tenant"] || event["variable_qpbx_tenant"],
      auth_user: event["variable_sip_h_X-QPBX-Auth-User"] || event["variable_qpbx_auth_user"],
      trunk_id: event["variable_sip_h_X-QPBX-Trunk"],
      destination: destination,
      # On a call Q-PBX placed for a company, whoever answered it.
      caller: if(reach, do: destination, else: event["Caller-Caller-ID-Number"]),
      reach: reach,
      # The carrier marked the caller private (Privacy: id): the number is not to be shown.
      private: event["Caller-Privacy-Hide-Number"] == "true",
      caller_name: if(!reach, do: event["Caller-Caller-ID-Name"]),
      # Placed by the portal or the API for a company admin to listen (#51); no SIP request can
      # set a qpbx_* variable.
      listen: event["variable_qpbx_listen"] == "true",
      # A wake-up call's id, placed by QPBX.Telephony.Wakeups.Scheduler (#52).
      wakeup: event["variable_qpbx_wakeup"],
      sip_call_id: event["variable_sip_call_id"]
    }

    state = %{
      call: call,
      action: nil,
      pending: nil,
      caller_ext: nil,
      lamps: %{},
      # The tenant the call was routed in (for a carrier call, the number's).
      tenant_id: call.tenant_id,
      transfer_history: event["variable_transfer_history"],
      awaiting_transfer: false,
      redirects: 0,
      # Call admission: destinations already admitted (number => seconds left), and the
      # carrier call being timed for usage ({meta, bridged_at}).
      admitted: %{},
      talking: nil,
      # Voicemail (leaving a message or the mailbox menu): QPBX.Telephony.VoicemailFlow state.
      vm: nil,
      # An IVR menu playing: QPBX.Telephony.IvrFlow state.
      ivr: nil,
      # An announcement playing: the step after it.
      played: nil,
      # The channel this call is bridged to, or nil: where a supervisor listens to the extension
      # it rings (#51).
      peer: nil,
      # The call this one listens to (#51), and whether it is an emergency call (QPBX.Telephony.Call.Emergency).
      listening: nil,
      emergency: false,
      # A wake-up call, or *68 setting one: QPBX.Telephony.WakeupFlow state.
      wakeup: nil,
      # Joining or in a conference room: QPBX.Telephony.ConferenceFlow state.
      conf: nil,
      # Asked for a dial rule's PIN: the router's action (QPBX.Telephony.DialPinFlow).
      pin: nil,
      # Waiting in a call queue, or talking to its agent: QPBX.Telephony.QueueFlow state.
      queue: nil,
      # The tenant's hold music file (looked up on the first dial; false: none).
      hold: nil,
      # Another phone picked this call up while it rang (feature code): the ringing ends
      # without its no-answer step, and the call ends with that conversation.
      picked: false,
      # Parked (call parking): %{slot, parker, timer}; QPBX.Telephony.Parked holds the slot.
      parked: nil,
      # Recording (QPBX.Telephony.Call.Recorder): its rule, what is being recorded.
      rec: nil,
      # Receiving a fax (QPBX.Telephony.Call.FaxCall): %{box_id, number, path, at, done}.
      fax: nil,
      # Listening for a fax tone (a mixed extension): the fax and the usual steps.
      detect: nil,
      # Waking a mobile app first (QPBX.Telephony.PushWake).
      push: nil,
      # Connected to a woken app that joined while the other phones rang (QPBX.Telephony.PushJoin).
      joined: nil,
      # call.* events (QPBX.Telephony.Call.Events): direction, the current dial rings,
      # extensions rung, connected to someone.
      direction: nil,
      ringing: false,
      rung: [],
      answered: false,
      answered_at: nil,
      # The caller's own channel is answered (an IVR, a greeting): a dial then rings silently
      # for FreeSWITCH (no progress events), so call.ringing goes out when the dial starts.
      up: false,
      # The steps it took, newest first (QPBX.Telephony.Call.Trail).
      path: [],
      started_at: DateTime.utc_now()
    }

    {:ok, state, {:continue, :route}}
  end

  # The record, events and lamps show a phone's number without the outside-line prefix (#87).
  defp without_prefix(%{source: :device} = call) do
    {number, _} = Router.without_prefix(safe_tenant(call.tenant_id), call.destination)
    %{call | destination: number}
  end

  defp without_prefix(call), do: call

  @impl true
  def handle_continue(:route, %{call: call} = s) do
    {action, tenant_id} = decide(call)
    s = %{s | tenant_id: tenant_id}
    # Its SIP messages are this tenant's (a carrier's call finds its tenant only here).
    QPBX.Telephony.Trace.Collector.claim(call.sip_call_id, tenant_id)
    Logger.info("call #{call.uuid}: #{call.source} #{call.caller} -> #{call.destination}")

    caller_ext =
      if call.source == :device,
        do: Router.caller_extension(safe_tenant(call.tenant_id), call.auth_user)

    # Lamps name a phone's caller by its extension, not its device login.
    call = if caller_ext, do: %{call | caller: caller_ext.number}, else: call
    call = without_prefix(call)

    # The phonebook's name for the caller (#50): events, push and the record carry it.
    call = %{call | caller_name: Map.get(action, :caller_name, call.caller_name)}
    s = Events.started(%{s | caller_ext: caller_ext, call: call}, action)

    take(call.uuid)

    for {app, arg} <- Cdrs.tags(call, tenant_id, Reach.from(call)),
        do: Connection.execute(call.uuid, app, arg, Ecto.UUID.generate())

    s =
      if caller_ext,
        do: lamp(s, caller_ext.number, caller_ext.domain, call.destination, "initiator", "early"),
        else: s

    # Concurrent call caps of the tenant (and of the calling extension) before anything rings.
    direction = if call.source == :trunk, do: :inbound, else: :internal
    s = Reach.answered(s)

    case admit_call(s, direction, caller_ext && caller_ext.id, action) do
      :ok -> {:noreply, run(action, s)}
      {:reject, cause} -> {:noreply, run(%{op: :reject, cause: cause}, s)}
    end
  end

  @doc false
  # The dialplan's 30 s hangup is for a call no process takes; a taken call cancels it (the
  # channel's own scheduled tasks). Not `park_timeout`: the park loop reads it once and checks it
  # between steps, so it ended menus, IVRs and voicemail after long ringing at 30 s.
  def take(uuid), do: Connection.execute(uuid, "sched_cancel", "", Ecto.UUID.generate())

  @doc false
  # Calls.claim_ringing/4: a phone picks this call up while an extension rings for it.
  @impl true
  def handle_call({:claim, tid, ext_id, by}, _from, s) do
    if pickable?(s, tid, ext_id) do
      Logger.info("call #{s.call.uuid}: picked up while ringing")
      s = s |> PushWake.over("answered_elsewhere") |> leave_current()
      s = Trail.result(s, :picked_up, %{by: by})
      {:reply, {:ok, s.call.uuid}, %{s | picked: true}}
    else
      {:reply, :no, s}
    end
  end

  @doc false
  # A phone dialled this call's slot: it gives itself up (no timeout, no slot, no lamp) and
  # returns its channel for the phone to intercept.
  @impl true
  def handle_call({:unpark, by}, _from, %{parked: %{slot: slot} = p} = s) do
    Process.cancel_timer(p.timer)
    Parked.release(s.tenant_id, slot)

    s =
      s
      |> lamp(slot, p.domain, s.call.caller, "recipient", "terminated")
      |> Events.retrieved(slot)
      |> Trail.add(%{type: "retrieve", slot: slot, by: by})

    {:reply, {:ok, s.call.uuid}, %{s | parked: nil, picked: true}}
  end

  def handle_call({:unpark, _by}, _from, s), do: {:reply, :no, s}

  @doc false
  # The API starts or stops recording (on demand only); `{:ok, recording?}`.
  @impl true
  def handle_call({:record, want}, _from, s) when want in [:start, :stop] do
    s =
      case {want, Recorder.recording?(s), s.rec} do
        {:start, false, %{mode: "on_demand"}} -> Recorder.toggle(s)
        {:stop, true, %{mode: "on_demand"}} -> Recorder.toggle(s)
        _ -> s
      end

    {:reply, {:ok, Recorder.recording?(s)}, s}
  end

  @doc false
  # Calls.summary/1: what the live-calls API shows.
  @impl true
  def handle_call(:summary, _from, s) do
    summary = %{
      call_id: s.call.uuid,
      tenant_id: s.tenant_id,
      direction: s.direction,
      from: Reach.from(s.call),
      to: s.call.destination,
      extension_id: s.caller_ext && s.caller_ext.id,
      # The extensions it rang: a dial's, and a ring group's members now.
      rung: Enum.uniq(s.rung ++ Map.values((s.action || %{})[:ring_exts] || %{})),
      answered: s.answered,
      answered_at: s.answered_at,
      recording: Recorder.recording?(s),
      started_at: s.started_at,
      media: s.call.media,
      peer: s.peer,
      listening: s.listening,
      emergency: s.emergency
    }

    {:reply, summary, s}
  end

  # The channel's events: QPBX.Telephony.Call.Channel.
  @impl true
  def handle_info({:event, "CHANNEL_BRIDGE", e} = m, s),
    do: Channel.handle(m, %{s | peer: peer(e)} |> PushJoin.bridged(e) |> PushWake.bridged(e))

  def handle_info({:event, "CHANNEL_UNBRIDGE", _e} = m, s),
    do: Channel.handle(m, %{s | peer: nil})

  def handle_info(message, s), do: Channel.handle(message, s)

  defp peer(e) do
    case e["Other-Leg-Unique-ID"] || e["Bridge-B-Unique-ID"] do
      nil -> nil
      uuid -> %{uuid: uuid}
    end
  end

  # Ringing (a dial under way, not answered) for that extension, or any, in that tenant; never
  # a call out to a carrier.
  defp pickable?(
         %{tenant_id: tid, answered: false, picked: false, joined: nil, pending: p} = s,
         tid,
         ext_id
       )
       when p != nil do
    action = s.action || %{}

    action[:op] == :dial and is_nil(action[:trunk_call]) and
      (is_nil(ext_id) or action[:ext_id] == ext_id)
  end

  defp pickable?(_s, _tid, _ext_id), do: false

  @doc false
  # What a finished bridge means for the next step.
  def outcome(e) do
    case e["variable_originate_disposition"] || e["variable_DIALSTATUS"] do
      d when d in ["SUCCESS", "ANSWER"] ->
        :answered

      d when d in ["USER_BUSY", "CALL_REJECTED", "BUSY"] ->
        :busy

      # Answered, then hung up before the bridge: during the recording played first (#29). A
      # refusal, not a carrier failure (no other trunk is tried, the caller hears busy).
      "NORMAL_CLEARING" ->
        :busy

      d
      when d in [
             "NO_ANSWER",
             "NO_USER_RESPONSE",
             "ALLOTTED_TIMEOUT",
             "USER_NOT_REGISTERED",
             "SUBSCRIBER_ABSENT",
             "NOANSWER"
           ] ->
        :no_answer

      d when d in ["ORIGINATOR_CANCEL", "CANCEL"] ->
        :cancelled

      _ ->
        :failed
    end
  end

  defp source("device"), do: :device
  defp source("trunk"), do: :trunk
  defp source("reach"), do: :reach
  defp source(_), do: :unknown
end
