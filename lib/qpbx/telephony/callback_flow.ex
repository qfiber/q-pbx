defmodule QPBX.Telephony.CallbackFlow do
  @moduledoc """
  A caller waiting in a queue asks to be called back instead (#53), for the call process beside
  `QPBX.Telephony.QueueFlow` (its state's `queue`). After the queue's `callback_after_seconds` they
  are told the key, and again with each announcement of their place; from then on it works. It
  stops the music and no agent is offered meanwhile (`Queues.choosing/2`), the place kept: the
  number is read back, their own or one typed when the queue allows it, and 1 confirms it. Only a
  number the company could call itself is taken (`Placed.callable?/2`). Confirmed, the call ends
  and `Callbacks` has it; anything else, and they wait on.
  """
  require Logger
  alias QPBX.Core.Numbers
  alias QPBX.Telephony.{Answer, Cache, Callbacks, Placed, QueueFlow, Queues}
  alias QPBX.Telephony.Call.{Steps, Trail}

  @refused {"playback", "ivr/ivr-callback_refused.wav"}

  @doc "Sets the time of the first offer, when the queue has callbacks."
  def timer(%{callback_enabled: true} = q),
    do: Process.send_after(self(), :queue_callback, q.callback_after_seconds * 1_000)

  def timer(_q), do: nil

  @doc "From now the key works; the caller is told."
  def open(%{queue: %{saying: true}} = s) do
    # After the sentence being said.
    Process.send_after(self(), :queue_callback, 1_000)
    s
  end

  def open(%{queue: qs} = s),
    do: QueueFlow.announce_now(%{s | queue: %{qs | callback_open: true}})

  @doc "What is said of it with an announcement: nothing before it is offered."
  def offer(%{callback_open: true, queue: q}),
    do: [
      {"playback",
       "file_string://silence_stream://300!ivr/ivr-callback_offer.wav!digits/#{q.callback_key}.wav"}
    ]

  def offer(_qs), do: []

  @doc "A key pressed while waiting. Not while an agent's phone rings for them: they are next."
  def key(key, %{queue: %{callback_open: true, offer: nil, choosing: nil} = qs} = s)
      when key == qs.queue.callback_key do
    Queues.choosing(qs.queue.id, true)
    QueueFlow.stop_playing(s)
    s = %{s | queue: %{qs | saying: false, held: nil}}

    case own_number(s) do
      nil when qs.queue.callback_other_number -> enter([], s)
      nil -> wait_on([@refused], s)
      number -> confirm(number, s)
    end
  end

  def key(_key, s), do: s

  @doc "What the caller was asked is answered (or not)."
  def next(_e, %{queue: %{choosing: %{step: :wait_on}} = qs} = s) do
    Queues.choosing(qs.queue.id, false)
    QueueFlow.resume(%{s | queue: %{qs | choosing: nil}})
  end

  def next(e, %{queue: %{choosing: %{step: :confirm} = asked} = qs} = s) do
    case e["variable_qpbx_callback_key"] do
      "1" -> accept(asked.number, s)
      "2" when qs.queue.callback_other_number and asked.tries < 3 -> enter([], s)
      _ -> wait_on([], s)
    end
  end

  def next(e, %{queue: %{choosing: %{step: :enter, tries: tries}}} = s) do
    typed = e["variable_qpbx_callback_number"] || ""

    case typed != "" && typed_number(typed, s) do
      false -> wait_on([], s)
      nil when tries < 2 -> enter([@refused], s)
      nil -> wait_on([@refused], s)
      number -> confirm(number, s)
    end
  end

  defp wait_on(apps, s) do
    s = choosing(s, %{step: :wait_on})
    if apps == [], do: next(nil, s), else: Steps.flow(apps, s)
  end

  defp enter(apps, %{queue: qs} = s) do
    tries = if qs.choosing, do: Map.get(qs.choosing, :tries, 0), else: 0

    ask =
      Answer.collect(
        "3 20 2 8000 #",
        "ivr/ivr-callback_enter.wav",
        "qpbx_callback_number",
        "^\\d+$"
      )

    Steps.flow(apps ++ [ask], choosing(s, %{step: :enter, tries: tries + 1}))
  end

  # "We will call you back on 0 5 0 ... If this is correct, press 1. For another number, press 2."
  defp confirm(number, %{queue: %{queue: q} = qs} = s) do
    digits = for <<d <- shown(number, s)>>, d in ?0..?9, do: "digits/#{<<d>>}.wav"

    files =
      ["ivr/ivr-callback_number.wav" | digits] ++
        ["silence_stream://300", "ivr/ivr-callback_confirm.wav"] ++
        if(q.callback_other_number, do: ["ivr/ivr-callback_other.wav"], else: [])

    ask =
      Answer.collect(
        "1 1 2 6000 #",
        "file_string://" <> Enum.join(files, "!"),
        "qpbx_callback_key",
        "[12]"
      )

    tries = if qs.choosing, do: Map.get(qs.choosing, :tries, 0), else: 0
    Steps.flow([ask], choosing(s, %{step: :confirm, number: number, tries: tries}))
  end

  # Taken: their place goes on without them.
  defp accept(number, %{queue: %{queue: q} = qs} = s) do
    {:ok, _} = Callbacks.request(q, QueueFlow.wait(s), number, qs.action[:shown])
    if qs.timer, do: Process.cancel_timer(qs.timer)
    QueueFlow.leave(s)
    Logger.info("call #{s.call.uuid}: to be called back from queue #{q.name}")
    s = Trail.add(s, %{type: "queue_callback", name: q.name, number: shown(number, s)})
    Steps.say("ivr/ivr-callback_done.wav", %{s | queue: nil, pending: nil})
  rescue
    e ->
      Logger.error("call #{s.call.uuid}: callback not taken: #{Exception.message(e)}")
      wait_on([@refused], s)
  end

  defp choosing(%{queue: qs} = s, step), do: %{s | queue: %{qs | choosing: step}}

  # A phone of the company: its extension.
  defp own_number(%{caller_ext: %{number: number}}), do: number
  defp own_number(s), do: typed_number(s.call.caller || "", s)

  defp typed_number(typed, s) do
    t = Cache.tenant(s.tenant_id)

    with {:ok, e164} <- Numbers.to_e164(typed, t.rule), true <- Placed.callable?(t, e164) do
      e164
    else
      _ -> nil
    end
  end

  defp shown(number, s), do: Numbers.display(number, Cache.tenant(s.tenant_id).rule)
end
