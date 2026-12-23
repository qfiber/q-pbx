defmodule QPBX.Web.CallTraceParts do
  @moduledoc """
  A call's diagnosis (`QPBX.Web.CallTraceLive`): the SIP ladder (a column per party, a row per
  message, each row opens to the message) and each leg's audio in plain numbers. The ladder is
  drawn left to right in every language, as such diagrams are.
  """
  use QPBX.Web, :html

  attr :trace, :map, required: true
  attr :product, :string, required: true

  def ladder(assigns) do
    assigns = assign(assigns, n: length(assigns.trace.lanes))

    ~H"""
    <div class="overflow-x-auto" dir="ltr" id="ladder">
      <div class="min-w-fit">
        <div
          class="grid gap-x-1 sticky top-0 bg-base-100 z-10 pb-2 border-b border-hairline"
          style={cols(@n)}
        >
          <span></span>
          <div :for={lane <- @trace.lanes} class="text-center px-1">
            <p class="text-sm font-semibold" dir="auto">{lane_label(lane, @product)}</p>
            <p :if={lane[:address]} class="text-[11px] text-muted font-mono">{lane.address}</p>
          </div>
        </div>
        <details :for={{row, i} <- Enum.with_index(@trace.rows)} class="group" id={"msg-#{i}"}>
          <summary
            class="grid gap-x-1 items-center cursor-pointer hover:bg-base-200 rounded py-0.5 list-none"
            style={cols(@n)}
          >
            <span class="text-[11px] text-muted tabular-nums text-end pe-2">
              +{seconds(row.offset_ms)}
            </span>
            <div :if={row.from && row.to} class="relative h-7" style={span(row)}>
              <div class={["absolute top-[60%] h-0.5", line_tone(row)]} style={inset(row)}></div>
              <span
                class={["absolute top-[60%] -translate-y-1/2 text-[10px]", label_tone(row)]}
                style={head(row)}
              >
                {if row.to > row.from, do: "▶", else: "◀"}
              </span>
              <span class={[
                "absolute inset-x-0 top-0 text-center text-xs font-medium truncate",
                label_tone(row)
              ]}>
                {row.label}
              </span>
            </div>
          </summary>
          <pre class="text-[11px] leading-snug bg-base-200 rounded p-3 my-1 overflow-x-auto whitespace-pre-wrap break-all">{row.text}</pre>
        </details>
      </div>
    </div>
    """
  end

  defp cols(n), do: "grid-template-columns: 4.5rem repeat(#{n}, minmax(7.5rem, 1fr))"

  # The arrow covers the columns from one party to the other; the line runs centre to centre.
  defp span(row) do
    {a, b} = Enum.min_max([row.from, row.to])
    "grid-column: #{a + 2} / #{b + 3}"
  end

  defp inset(row) do
    {a, b} = Enum.min_max([row.from, row.to])
    half = 100 / (2 * (b - a + 1))
    "left: #{half}%; right: #{half}%"
  end

  defp head(row) do
    {a, b} = Enum.min_max([row.from, row.to])
    half = 100 / (2 * (b - a + 1))
    if row.to > row.from, do: "right: calc(#{half}% - 4px)", else: "left: calc(#{half}% - 4px)"
  end

  defp line_tone(%{message: %{status: nil}}), do: "bg-primary"
  defp line_tone(%{message: %{status: s}}) when s < 200, do: "bg-base-300"
  defp line_tone(%{message: %{status: s}}) when s < 300, do: "bg-success"
  defp line_tone(_), do: "bg-error"

  defp label_tone(%{message: %{status: nil}}), do: "text-primary"
  defp label_tone(%{message: %{status: s}}) when s < 200, do: "text-muted"
  defp label_tone(%{message: %{status: s}}) when s < 300, do: "text-success"
  defp label_tone(_), do: "text-error"

  defp seconds(ms), do: :erlang.float_to_binary(ms / 1000, decimals: 3)

  @doc "A lane's name: who that party is (`product`: the name of ours, the reader's brand)."
  def lane_label(%{kind: :qpbx}, product), do: product
  def lane_label(%{kind: :freeswitch}, _), do: "FreeSWITCH"

  def lane_label(%{label: {:phone, who}}, _) when is_binary(who),
    do: gettext("Phone %{who}", who: who)

  def lane_label(%{label: {:phone, _}}, _), do: gettext("Phone")

  def lane_label(%{label: {:carrier, name}}, _) when is_binary(name),
    do: gettext("Carrier %{name}", name: name)

  def lane_label(%{label: {:carrier, _}}, _), do: gettext("Carrier")
  def lane_label(_, _), do: gettext("Other side")

  ## Audio

  attr :leg, :map, required: true
  attr :audio, :map, default: nil
  attr :tz, :string, required: true

  def leg_card(assigns) do
    ~H"""
    <section class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-4 space-y-2">
      <div class="flex flex-wrap items-center gap-2">
        <.chip tone={:plain}>{leg_title(@leg)}</.chip>
        <span class="text-sm" dir="auto">{@leg.caller_number} → {@leg.destination}</span>
        <span class="text-xs text-muted ms-auto">{@leg.hangup_cause}</span>
      </div>
      <p :if={is_nil(@audio)} class="text-sm text-muted">{gettext("No audio on this leg.")}</p>
      <div :if={@audio} class="grid sm:grid-cols-2 gap-3 text-sm">
        <div class={[
          "rounded-[10px] p-3",
          if(@audio.in.packets == 0, do: "bg-error/10", else: "bg-base-200")
        ]}>
          <p class="text-xs text-muted mb-1">{gettext("Audio received from the other side")}</p>
          <p class="font-semibold tabular-nums">
            {packets(@audio.in.packets)}
          </p>
          <p :if={@audio.in.loss_pct} class="text-xs tabular-nums">
            {gettext("%{pct}% lost", pct: @audio.in.loss_pct)}{if @audio.in.jitter_ms,
              do: " · " <> gettext("jitter %{ms} ms", ms: @audio.in.jitter_ms)}{if @audio.in.mos,
              do: " · MOS #{@audio.in.mos}"}
          </p>
          <p :if={@audio.in.packets == 0} class="text-xs text-error mt-1">
            {gettext("No audio arrived from this side.")}
          </p>
        </div>
        <div class={[
          "rounded-[10px] p-3",
          if(@audio.out.packets == 0, do: "bg-error/10", else: "bg-base-200")
        ]}>
          <p class="text-xs text-muted mb-1">{gettext("Audio sent to the other side")}</p>
          <p class="font-semibold tabular-nums">{packets(@audio.out.packets)}</p>
        </div>
      </div>
      <p :if={@audio && @audio.codec} class="text-xs text-muted">
        {gettext("Codec %{codec}", codec: @audio.codec)}
        <span :if={@audio.announced} dir="ltr">
          · {gettext("announced %{a}", a: @audio.announced)}{if @audio.corrected,
            do: ", " <> gettext("audio came from %{b}", b: @audio.actual)}
        </span>
      </p>
    </section>
    """
  end

  defp leg_title(%{leg: "a"}), do: gettext("Caller's leg")
  defp leg_title(_), do: gettext("Called leg")

  defp packets(nil), do: "—"
  defp packets(n), do: ngettext("1 packet", "%{count} packets", n)
end
