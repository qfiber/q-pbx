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

  With the queue's `callback_enabled` a key during the wait asks to be called back
  (`QPBX.Telephony.CallbackFlow`, `choosing` while they do). The call back, answered, starts here
  too (the action's `callback`): it takes over the caller's place and the agent kept for it, who
  rings once the caller has heard why they are called.

  Each wait is a `queue_calls` row and `QueueEvent`s: joined, answered, abandoned (hung up while
  waiting), overflow. A call back has the row and the events of its callback instead
  (`QPBX.Telephony.Callbacks`).
  """
  require Logger
  alias QPBX.Events
  alias QPBX.Events.QueueEvent
  alias QPBX.Repo

  alias QPBX.Telephony.{
    Answer,
    Cache,
    CallbackFlow,
    Callbacks,
    Calls,
    QueueCall,
    Queues,
    Router
  }

  alias QPBX.Telephony.Call.{Recorder, Steps, Trail}
  alias QPBX.Telephony.ESL.Connection

  # The first announcement, after joining: an agent free at once is not held up by it.
  @first_announcement 2_000

  @doc """
  Waits in the queue of action `a` (`op: :queue`): answered first; the queue joined once the
  answer is done (`completed/2`), since an offer's `uuid_break all` would drop the queued answer.
  """
  def start(%{queue: q} = a, s) do
    s = Steps.hold_music(s, q.hold_prompt_id)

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
      due: false,
      # The callback this call is (#53); it may be asked for now; being asked for: its step.
      callback: a[:callback],
      callback_open: false,
      choosing: nil
    }

    begin(%{s | queue: queue, action: a})
  end

  # Called back: in their place at once, with the agent kept for them, who rings after the words.
  defp begin(%{queue: %{callback: id} = qs} = s) when is_binary(id) do
    joined = Callbacks.joined_at(id) || qs.joined_at
    s = %{s | queue: %{qs | joined_at: joined}}
    {:ok, engine, agents} = Queues.take(qs.queue, s.tenant_id, id, info(s))
    Callbacks.taken(id)
    waiting_timers(qs.queue)
    queue = %{s.queue | engine: Process.monitor(engine), saying: true, held: agents}
    words = {"playback", "ivr/ivr-callback_connecting.wav"}
    Steps.flow(Answer.apps() ++ [words], %{s | queue: queue})
  end

  defp begin(s) do
    publish(s, "joined")
    Steps.flow(Answer.apps(), s)
  end

  @doc "Rings the agents offered; none of them reachable: the queue hears it at once."
  # Choosing to be called back (#53): the queue is told again, after a restart, that it waits.
  def offer(_agents, %{queue: %{choosing: %{}} = qs} = s) do
    Queues.choosing(qs.queue.id, true)
    s
  end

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
    over(s, "answered")
  end

  @doc "The answer, the music or an offer's dial ended (its application completed)."
  def completed(_e, %{queue: %{engine: nil} = qs} = s) do
    {:ok, engine} = join(s)
    waiting_timers(qs.queue)
    CallbackFlow.timer(qs.queue)
    Steps.flow([music(s)], %{s | queue: %{qs | engine: Process.monitor(engine)}})
  end

  def completed(e, %{queue: %{choosing: %{}}} = s), do: CallbackFlow.next(e, s)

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
        if qs.due, do: say_standing(s), else: resume(s)
    end
  end

  defp waiting_timers(queue) do
    if queue.announce_seconds,
      do: Process.send_after(self(), :queue_announce, @first_announcement)
  end

  @doc "The caller hears the music again."
  def resume(s), do: Steps.flow([music(s)], s)

  @doc "Time to say the caller's position and estimated wait; the next time is set."
  def announce(%{queue: %{agent: nil} = qs} = s) do
    Process.send_after(self(), :queue_announce, qs.queue.announce_seconds * 1_000)
    announce_now(s)
  end

  def announce(s), do: s

  @doc "Says what a waiting caller is told, now or once the phone ringing for them has not answered."
  def announce_now(%{queue: qs} = s) do
    cond do
      qs.offer ->
        %{s | queue: %{qs | due: true}}

      qs.saying or qs.choosing ->
        s

      true ->
        stop_playing(s)
        say_standing(s)
    end
  end

  @doc "Ends what the caller hears: the next application can start."
  def stop_playing(s), do: Connection.api(s.call.uuid, "uuid_break #{s.call.uuid} all")

  # Their place, when the queue tells it; how to be called back, once that is offered.
  defp say_standing(%{queue: %{queue: q} = qs} = s) do
    standing = q.announce_seconds && Queues.standing(q.id)
    words = if(standing, do: [{:standing, standing}], else: []) ++ CallbackFlow.offer(qs)
    s = %{s | queue: %{qs | saying: words != [], due: false}}
    if words == [], do: resume(s), else: Steps.flow(words, s)
  end

  @doc "Waited the queue's longest: the overflow destination."
  def timeout(%{queue: %{choosing: %{}}} = s) do
    # They finish choosing first, within a minute or so.
    Process.send_after(self(), :queue_timeout, 2_000)
    s
  end

  def timeout(%{queue: %{agent: nil} = qs} = s) do
    leave(s)
    stop_playing(s)
    s = over(%{s | queue: %{qs | timer: nil}}, "overflow")
    Logger.info("call #{s.call.uuid}: waited #{waited(s)} s in queue #{qs.queue.name}; overflow")
    s = Trail.add(Trail.result(s, :no_answer), %{type: "queue_overflow", name: qs.queue.name})
    Steps.run(qs.action.overflow, %{s | queue: nil, pending: nil})
  end

  def timeout(s), do: s

  @doc "Out of the queue, and no longer told when its process restarts."
  def leave(%{queue: %{engine: nil}}), do: :ok

  def leave(%{queue: qs}) do
    Process.demonitor(qs.engine, [:flush])
    Queues.leave(qs.queue.id)
  end

  @doc "The queue's process restarted: the caller joins again."
  def rejoin(%{queue: %{agent: nil} = qs} = s) do
    {:ok, engine} = join(s)
    %{s | queue: %{qs | engine: Process.monitor(engine)}}
  end

  def rejoin(s), do: s

  @doc "The caller hung up: still waiting, that is an abandoned call."
  def hangup(%{queue: %{agent: nil}} = s), do: over(s, "abandoned")
  def hangup(s), do: s

  defp join(%{queue: qs} = s), do: Queues.join(qs.queue, s.tenant_id, info(s))

  defp info(%{queue: qs} = s),
    do: %{
      call_id: s.call.uuid,
      caller: s.call.caller,
      since: qs.joined_at,
      callback: qs.callback
    }

  # `playback`, not `endless_playback`: that one starts its file again on a break (uuid_break),
  # and commands sent meanwhile wait behind it when it runs nested (after an offer's dial).
  defp music(%{hold: path}) when is_binary(path), do: {"playback", path}
  # Without hold music: the company's ring tone, as the call process's other waits.
  defp music(s), do: {"playback", "tone_stream://#{Steps.ring_tone(s)};loops=-1"}

  defp waited(%{queue: qs}), do: DateTime.diff(DateTime.utc_now(), qs.joined_at)

  # The wait is over: its row and its event.
  defp over(%{queue: %{callback: nil} = qs} = s, outcome) do
    recorded(s, fn ->
      wait = Map.merge(wait(s), %{left_at: DateTime.utc_now(), outcome: outcome})
      wrapup = if outcome == "answered", do: qs.queue.wrapup_seconds
      %QueueCall{} |> struct!(wait) |> struct!(wrapup_seconds: wrapup) |> Repo.insert!()
    end)

    publish(s, outcome)
  end

  # A call back's: the callback's own (#53).
  defp over(%{queue: %{callback: id, queue: q} = qs} = s, outcome) do
    recorded(s, fn ->
      fields = [callback_call_uuid: s.call.uuid, missed: qs.missed]

      case outcome do
        "answered" ->
          fields = [agent_extension_id: qs.agent, wrapup_seconds: q.wrapup_seconds] ++ fields
          Callbacks.answered(id, fields, q.name)

        "abandoned" ->
          Callbacks.failed(id, "hung_up", fields, q.name)

        "overflow" ->
          Callbacks.failed(id, "overflow", fields, q.name)
      end
    end)

    s
  end

  defp recorded(s, fun) do
    fun.()
  rescue
    e -> Logger.error("call #{s.call.uuid}: queue call not recorded: #{Exception.message(e)}")
  end

  @doc "The fields of this wait's row (`QueueCall`) that hold however it ends."
  def wait(%{queue: qs} = s),
    do: %{
      tenant_id: s.tenant_id,
      queue_id: qs.queue.id,
      call_uuid: s.call.uuid,
      caller_number: s.call.caller,
      joined_at: qs.joined_at,
      agent_extension_id: qs.agent,
      missed: qs.missed
    }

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
