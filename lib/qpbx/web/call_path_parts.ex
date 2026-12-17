defmodule QPBX.Web.CallPathParts do
  @moduledoc """
  The path a call took (`QPBX.Telephony.call_trace/2`'s `path`, steps as `QPBX.Telephony.Call.Trail`
  lists them) in plain words: a line per step on the call's page, and the same text in the API.
  """
  use QPBX.Web, :html

  @icons %{
    "number" => "hero-hashtag",
    "incoming_rule" => "hero-funnel",
    "time_condition" => "hero-clock",
    "queue_overflow" => "hero-clock",
    "queue_callback" => "hero-phone-arrow-up-right",
    "park_timeout" => "hero-clock",
    "ring_group" => "hero-user-group",
    "queue" => "hero-queue-list",
    "ivr" => "hero-squares-2x2",
    "ivr_key" => "hero-cursor-arrow-rays",
    "announcement" => "hero-play-circle",
    "voice_agent" => "hero-sparkles",
    "conference" => "hero-chat-bubble-left-right",
    "fax" => "hero-document-text",
    "ring" => "hero-phone",
    "unavailable" => "hero-minus-circle",
    "forward" => "hero-arrow-uturn-right",
    "transfer" => "hero-arrow-uturn-right",
    "park" => "hero-pause-circle",
    "retrieve" => "hero-pause-circle",
    "voicemail" => "hero-inbox",
    "page" => "hero-megaphone",
    "listen" => "hero-eye",
    "listened" => "hero-eye",
    "recording" => "hero-microphone",
    "recording_stopped" => "hero-microphone",
    "refused" => "hero-x-circle",
    "emergency_callback" => "hero-lifebuoy"
  }

  attr :steps, :list, required: true
  attr :tz, :string, required: true

  def path(assigns) do
    ~H"""
    <section
      class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-4"
      id="call-path"
    >
      <h2 class="font-semibold mb-3">{gettext("The call's path")}</h2>
      <ol>
        <li :for={{step, i} <- Enum.with_index(@steps)} :key={i} class="flex gap-3 group">
          <span class="flex flex-col items-center">
            <span class={["size-7 shrink-0 rounded-[8px] grid place-items-center", step_tone(step)]}>
              <.icon name={step_icon(step["type"])} class="size-4" />
            </span>
            <span class="w-px grow bg-hairline group-last:hidden"></span>
          </span>
          <span class="grow pb-4 group-last:pb-0 pt-1 text-sm" dir="auto">{text(step)}</span>
          <span class="pt-1 text-xs text-muted tabular-nums" dir="ltr">
            {time(step["at"], @tz)}
          </span>
        </li>
      </ol>
    </section>
    """
  end

  defp time(at, tz) do
    case DateTime.from_iso8601(at || "") do
      {:ok, at, _} -> local_time(at, tz, :clock_seconds)
      _ -> ""
    end
  end

  defp step_icon(type), do: Map.get(@icons, type, "hero-phone-arrow-up-right")

  defp step_tone(%{"result" => "answered"}), do: "bg-success/15 text-success"
  defp step_tone(%{"type" => "refused"}), do: "bg-error/10 text-error"
  defp step_tone(_), do: "bg-accent-pale text-secondary"

  @doc "One step as a sentence."
  @spec text(map) :: String.t()
  def text(step)

  def text(%{"type" => "number", "number" => n}),
    do: gettext("Came in on %{number}", number: ltr(n))

  def text(%{"type" => "incoming_rule", "name" => name}),
    do: gettext("Incoming call rule %{name}", name: name)

  def text(%{"type" => "time_condition", "name" => name, "result" => "open"}),
    do: gettext("Time condition %{name}: open", name: name)

  def text(%{"type" => "time_condition", "name" => name}),
    do: gettext("Time condition %{name}: closed", name: name)

  def text(%{"type" => "ring_group", "name" => name}),
    do: gettext("Ring group %{name}", name: name)

  def text(%{"type" => "queue", "name" => name}),
    do: gettext("Waited in the queue %{name}", name: name)

  def text(%{"type" => "queue_overflow", "name" => name}),
    do: gettext("Waited too long in the queue %{name}", name: name)

  def text(%{"type" => "queue_callback", "name" => name, "number" => n}),
    do:
      gettext("Asked the queue %{name} for a call back on %{number}", name: name, number: ltr(n))

  def text(%{"type" => "ivr", "name" => name}), do: gettext("Menu %{name}", name: name)
  def text(%{"type" => "ivr_key", "key" => nil}), do: gettext("Pressed nothing")

  def text(%{"type" => "announcement", "name" => name}),
    do: gettext("Heard the announcement %{name}", name: name)

  def text(%{"type" => "voice_agent", "name" => name}),
    do: gettext("AI voice agent %{name}", name: name)

  def text(%{"type" => "ivr_key", "key" => key, "result" => "ok"}),
    do: gettext("Pressed %{key}", key: ltr(key))

  def text(%{"type" => "ivr_key", "key" => key}),
    do: gettext("Pressed %{key}, which the menu does not have", key: ltr(key))

  def text(%{"type" => "conference", "name" => name}),
    do: gettext("Joined the conference room %{name}", name: name)

  def text(%{"type" => "fax"}), do: gettext("Received as a fax")

  def text(%{"type" => "emergency_callback", "number" => n}),
    do: gettext("A call back after an emergency call: %{number} rung first", number: ltr(n))

  def text(%{"type" => "unavailable", "number" => n, "reason" => "dnd"}),
    do: gettext("%{number} is on do not disturb", number: ltr(n))

  def text(%{"type" => "unavailable", "number" => n}),
    do: gettext("%{number} is on a call", number: ltr(n))

  def text(%{"type" => "forward", "number" => n, "to" => to, "reason" => reason}) do
    values = [number: ltr(n), to: ltr(to)]

    case reason do
      "busy" -> gettext("%{number} is busy: forwarded to %{to}", values)
      "no_answer" -> gettext("%{number} did not answer: forwarded to %{to}", values)
      _ -> gettext("%{number} forwards every call to %{to}", values)
    end
  end

  def text(%{"type" => "ring", "result" => "answered", "by" => by, "numbers" => numbers} = step)
      when is_binary(by) and numbers != [by],
      do: gettext("%{rang}: %{number} answered", rang: rang(step), number: ltr(by))

  def text(%{"type" => "ring", "result" => "picked_up", "by" => by} = step),
    do: gettext("%{rang}: picked up by %{number}", rang: rang(step), number: ltr(by))

  def text(%{"type" => "ring", "result" => "redirected", "to" => to} = step),
    do: gettext("%{rang}: redirected to %{to}", rang: rang(step), to: ltr(to))

  def text(%{"type" => "ring", "result" => result} = step) do
    rang = rang(step)

    case result do
      "answered" -> gettext("%{rang}: answered", rang: rang)
      "busy" -> gettext("%{rang}: busy", rang: rang)
      "no_answer" -> gettext("%{rang}: no answer", rang: rang)
      "cancelled" -> gettext("%{rang}: the caller hung up", rang: rang)
      _ -> gettext("%{rang}: could not be reached", rang: rang)
    end
  end

  def text(%{"type" => "transfer", "to" => to}),
    do: gettext("Transferred to %{to}", to: ltr(to))

  def text(%{"type" => "park", "slot" => slot}),
    do: gettext("Parked in %{slot}", slot: ltr(slot))

  def text(%{"type" => "retrieve", "slot" => slot, "by" => by}),
    do: gettext("Taken from %{slot} by %{number}", slot: ltr(slot), number: ltr(by))

  def text(%{"type" => "park_timeout"}), do: gettext("Parked too long: back to who parked it")

  def text(%{"type" => "voicemail", "number" => n}),
    do: gettext("Voicemail of %{number}", number: ltr(n))

  def text(%{"type" => "page", "numbers" => numbers}),
    do: gettext("Announced to %{numbers}", numbers: ltr(numbers))

  def text(%{"type" => "listen", "number" => n, "mode" => "whisper"}),
    do: gettext("Whispered on the call of %{number}", number: ltr(n))

  def text(%{"type" => "listen", "number" => n, "mode" => "barge"}),
    do: gettext("Joined the call of %{number}", number: ltr(n))

  def text(%{"type" => "listen", "number" => n}),
    do: gettext("Listened to the call of %{number}", number: ltr(n))

  def text(%{"type" => "listened", "number" => "portal"}),
    do: gettext("Listened to from the portal")

  def text(%{"type" => "listened", "number" => n}),
    do: gettext("Listened to by %{number}", number: ltr(n))

  def text(%{"type" => "feature", "number" => n}),
    do: gettext("Feature code %{number}", number: ltr(n))

  def text(%{"type" => "pickup"}), do: gettext("Picked up a call ringing another phone")
  def text(%{"type" => "recording"}), do: gettext("Recording started")
  def text(%{"type" => "recording_stopped"}), do: gettext("Recording stopped")

  def text(%{"type" => "refused", "name" => rule}) when is_binary(rule),
    do: gettext("Blocked by the dial rule %{rule}", rule: rule)

  def text(%{"type" => "refused", "cause" => cause}) do
    case cause do
      "NORMAL_CLEARING" -> gettext("Hung up")
      "NO_ANSWER" -> gettext("Ended: nobody answered")
      "USER_BUSY" -> gettext("Ended: busy")
      "CALL_REJECTED" -> gettext("Refused")
      "UNALLOCATED_NUMBER" -> gettext("Ended: nothing has this number")
      "NO_ROUTE_DESTINATION" -> gettext("Ended: no way out to this number")
      _ -> gettext("Ended: the call could not be completed")
    end
  end

  # A kind newer than this page.
  def text(%{"type" => type}), do: type

  defp rang(%{"numbers" => numbers, "trunk" => trunk}) when is_binary(trunk),
    do: gettext("Called %{numbers} through %{trunk}", numbers: ltr(numbers), trunk: trunk)

  defp rang(%{"numbers" => numbers}), do: gettext("Rang %{numbers}", numbers: ltr(numbers))

  # Numbers read left to right inside Arabic text (Unicode isolates).
  defp ltr(nil), do: nil
  defp ltr(numbers) when is_list(numbers), do: Enum.map_join(numbers, ", ", &ltr/1)
  defp ltr(number), do: "\u2066#{number}\u2069"
end
