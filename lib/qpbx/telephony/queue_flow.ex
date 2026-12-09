defmodule QPBX.Telephony.QueueFlow do
  @moduledoc """
  A caller waiting in a call queue, for the call process (`QPBX.Telephony.Call`; its state's
  `queue`). The call is answered and hears the tenant's hold music (ringing without one) while
  `QPBX.Telephony.Queues` decides. An offer (`{:queue_offer, ext_ids}`) rings those agents' phones
  for the queue's `ring_seconds`, the caller still hearing the music; answered, the caller and the
  agent talk and the call ends with that conversation; not answered, the music again until the
  next offer. After `max_wait_seconds` the caller leaves for the overflow destination.

  With the queue's `announce_seconds` the caller hears their position and estimated wait soon
  after joining and then every so often, instead of the music. Not while an agent's phone rings:
  then once that offer has failed. An offer coming meanwhile waits for the sentence to end.

  Each wait is a `queue_calls` row and `QueueEvent`s: joined, answered, abandoned (hung up while
  waiting), overflow.
  """
  require Logger
  alias QPBX.Events
  alias QPBX.Events.QueueEvent
  alias QPBX.Repo
  alias QPBX.Telephony.{Answer, Cache, Calls, QueueCall, Queues, Router}
  alias QPBX.Telephony.Call.{Recorder, Steps, Trail}
  alias QPBX.Telephony.ESL.Connection

  # Without hold music: ringing (Israel's ring tone, as the call process's other waits).
  @ring "tone_stream://%(1000,3000,400);loops=-1"

  # The first announcement, after joining: an agent free at once is not held up by it.
  @first_announcement 2_000

  @doc """
  Waits in the queue of action `a` (`op: :queue`): answered first; the queue joined once the
  answer is done (`completed/2`), since an offer's `uuid_break all` would drop the queued answer.
  """
  def start(%{queue: q} = a, s) do
    s = Steps.hold_music(s)

    timer =
      q.max_wait_seconds && Process.send_after(self(), :queue_timeout, q.max_wait_seconds * 1_000)

    # `action`: the queue's own (an agent's dial replaces the call's action meanwhile).
    queue = %{
      queue: q,
      action: a,
      joined_at: DateTime.utc_now(),
      engine: nil,
      timer: timer,
      offer: nil,
      exts: %{},
      missed: [],
      agent: nil,
      # The position is being said; an offer that came meanwhile; one was due while a phone rang.
      saying: false,
      held: nil,
      due: false
    }

    s = %{s | queue: queue, action: a}
    publish(s, "joined")
    Steps.flow(Answer.apps(), s)
  end

  @doc "Rings the agents offered; none of them reachable: the queue hears it at once."
  def offer(agents, %{queue: %{agent: nil, saying: true} = qs} = s),
    do: %{s | queue: %{qs | held: agents}}

  def offer(agents, %{queue: %{agent: nil} = qs} = s) do
    t = Cache.tenant(s.tenant_id)
    exts = for id <- agents, %{dnd: false} = ext <- [t && Cache.extension(t, :id, id)], do: ext
    legs = Enum.flat_map(exts, &Router.device_legs(&1, t))

    if legs == [] do
      Queues.missed(qs.queue.id, :failed)
      s
    else
      # The music stops; the caller hears it again as the agents ring (`music: true`).
      Connection.api(s.call.uuid, "uuid_break #{s.call.uuid} all")

      action = %{
        op: :dial,
        dial: Router.globals(qs.action.caller) <> Enum.join(legs, ","),
        timeout: qs.queue.ring_seconds,
        ring_exts: Map.new(exts, &{&1.number, &1.id}),
        music: true,
        trunk_call: nil,
        # Its outcome comes back to `completed/2`; only a bridge that cannot start uses these.
        busy: nil,
        no_answer: nil,
        failed: Router.reject("NORMAL_TEMPORARY_FAILURE")
      }

      queue = %{qs | offer: agents, exts: action.ring_exts}
      Steps.dial(action, %{s | queue: queue, pending: nil})
    end
  end

  # An offer to a caller already connected or gone: given back.
  def offer(_agents, %{queue: %{queue: q}} = s) do
    Queues.missed(q.id, :no_answer)
    s
  end

  def offer(_agents, s), do: s

  @doc "An agent answered: the caller's wait is over (`queue_calls`, `queue.answered`)."
  def bridged(e, %{queue: qs} = s) do
    ext_id = qs.exts[Recorder.answering(e)] || List.first(qs.offer)
    Queues.answered(qs.queue.id, ext_id)
    if ext_id, do: Calls.mark_in_use(ext_id)
    if qs.timer, do: Process.cancel_timer(qs.timer)
    s = %{s | queue: %{qs | offer: nil, agent: ext_id, timer: nil}}
    record(s, "answered")
    publish(s, "answered")
  end

  @doc "The answer, the music or an offer's dial ended (its application completed)."
  def completed(_e, %{queue: %{engine: nil} = qs} = s) do
    {:ok, engine} = join(s)

    if qs.queue.announce_seconds,
      do: Process.send_after(self(), :queue_announce, @first_announcement)

    Steps.flow([music(s)], %{s | queue: %{qs | engine: Process.monitor(engine)}})
  end

  # The music's file ended by itself: again. Or the announcement did: the music, and the offer
  # that waited for it.
  def completed(_e, %{queue: %{offer: nil, agent: nil, held: held} = qs} = s) do
    s = Steps.flow([music(s)], %{s | queue: %{qs | saying: false, held: nil}})
    if held, do: offer(held, s), else: s
  end

  def completed(e, %{queue: qs} = s) do
    case QPBX.Telephony.Call.outcome(e) do
      :answered ->
        # The conversation is over: so is the call.
        Connection.hangup(s.call.uuid, "NORMAL_CLEARING")
        s

      :cancelled ->
        s

      outcome ->
        # A phone that could not be reached is not a call its agent missed.
        {why, missed} = if outcome == :failed, do: {:failed, []}, else: {:no_answer, qs.offer}
        Queues.missed(qs.queue.id, why)
        queue = %{qs | offer: nil, missed: qs.missed ++ missed}
        s = Trail.result(%{s | queue: queue, action: qs.action}, outcome)
        if qs.due, do: say_standing(s), else: Steps.flow([music(s)], s)
    end
  end

  @doc "Time to say the caller's position and estimated wait; the next time is set."
  def announce(%{queue: %{agent: nil} = qs} = s) do
    Process.send_after(self(), :queue_announce, qs.queue.announce_seconds * 1_000)

    cond do
      qs.offer ->
        %{s | queue: %{qs | due: true}}

      qs.saying ->
        s

      true ->
        Connection.api(s.call.uuid, "uuid_break #{s.call.uuid} all")
        say_standing(s)
    end
  end

  def announce(s), do: s

  defp say_standing(%{queue: qs} = s) do
    apps = qs.queue.id |> Queues.standing() |> standing_apps()
    saying = apps != []
    apps = if saying, do: apps, else: [music(s)]
    Steps.flow(apps, %{s | queue: %{qs | saying: saying, due: false}})
  end

  @doc """
  The applications that say a caller's `Queues.standing/1`: "You are number three in line. Your
  estimated hold time is five minutes" (rounded up; without an estimate, the position only).

  shortcut: English for every tenant; the tenant's language once our own prompts are recorded
  (#12). `ivr-you_are_number_one` is a joke recording: never use it.
  """
  def standing_apps(nil), do: []

  def standing_apps({position, wait}) do
    # A breath between the music and the voice.
    [
      {"playback", "file_string://silence_stream://400!ivr/ivr-you_are_number.wav"},
      Answer.say_number(position),
      {"playback", "ivr/ivr-in_line.wav"}
    ] ++ wait_apps(wait)
  end

  defp wait_apps(nil), do: []

  defp wait_apps(ms) when ms <= 60_000,
    do: [
      {"playback",
       "file_string://silence_stream://300!ivr/ivr-estimated_hold_time.wav!ivr/ivr-less_than.wav"},
      Answer.say_number(1),
      {"playback", "time/minute.wav"}
    ]

  defp wait_apps(ms),
    do: [
      {"playback", "file_string://silence_stream://300!ivr/ivr-estimated_hold_time.wav"},
      Answer.say_number(ceil(ms / 60_000)),
      {"playback", "time/minutes.wav"}
    ]

  @doc "Waited the queue's longest: the overflow destination."
  def timeout(%{queue: %{agent: nil} = qs} = s) do
    if qs.engine, do: Queues.leave(qs.queue.id)
    Connection.api(s.call.uuid, "uuid_break #{s.call.uuid} all")
    s = %{s | queue: %{qs | timer: nil}}
    record(s, "overflow")
    publish(s, "overflow")
    Logger.info("call #{s.call.uuid}: waited #{waited(s)} s in queue #{qs.queue.name}; overflow")
    s = Trail.add(Trail.result(s, :no_answer), %{type: "queue_overflow", name: qs.queue.name})
    Steps.run(qs.action.overflow, %{s | queue: nil, pending: nil})
  end

  def timeout(s), do: s

  @doc "The queue's process restarted: the caller joins again."
  def rejoin(%{queue: %{agent: nil} = qs} = s) do
    {:ok, engine} = join(s)
    %{s | queue: %{qs | engine: Process.monitor(engine)}}
  end

  def rejoin(s), do: s

  @doc "The caller hung up: still waiting, that is an abandoned call."
  def hangup(%{queue: %{agent: nil}} = s) do
    record(s, "abandoned")
    publish(s, "abandoned")
  end

  def hangup(s), do: s

  defp join(%{queue: qs} = s),
    do:
      Queues.join(qs.queue, s.tenant_id, %{
        call_id: s.call.uuid,
        caller: s.call.caller,
        since: qs.joined_at
      })

  # `playback`, not `endless_playback`: that one starts its file again on a break (uuid_break),
  # and commands sent meanwhile wait behind it when it runs nested (after an offer's dial).
  defp music(%{hold: path}) when is_binary(path), do: {"playback", path}
  defp music(_s), do: {"playback", @ring}

  defp waited(%{queue: qs}), do: DateTime.diff(DateTime.utc_now(), qs.joined_at)

  defp record(%{queue: qs} = s, outcome) do
    Repo.insert!(%QueueCall{
      tenant_id: s.tenant_id,
      queue_id: qs.queue.id,
      call_uuid: s.call.uuid,
      caller_number: s.call.caller,
      joined_at: qs.joined_at,
      left_at: DateTime.utc_now(),
      outcome: outcome,
      agent_extension_id: qs.agent,
      missed: qs.missed,
      wrapup_seconds: if(outcome == "answered", do: qs.queue.wrapup_seconds)
    })
  rescue
    e -> Logger.error("call #{s.call.uuid}: queue call not recorded: #{Exception.message(e)}")
  end

  defp publish(%{queue: qs} = s, type) do
    Events.publish(%QueueEvent{
      type: type,
      tenant_id: s.tenant_id,
      queue_id: qs.queue.id,
      queue_name: qs.queue.name,
      call_id: s.call.uuid,
      caller: s.call.caller,
      agent_extension_id: qs.agent,
      waited_seconds: if(type == "joined", do: 0, else: waited(s)),
      at: DateTime.utc_now()
    })

    s
  end
end
