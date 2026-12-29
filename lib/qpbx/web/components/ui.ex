defmodule QPBX.Web.UI do
  @moduledoc """
  The portal's shared pieces beyond the core components (imported on every page): a letter
  avatar, a coloured chip, a titled section inside a form card and a smaller group inside it,
  the form's action bar, and the setup-link notice. Pages compose these instead of repeating
  markup; long lists use `QPBX.Web.PagedTable`.
  """
  use Phoenix.Component
  use Gettext, backend: QPBX.Web.Gettext
  import QPBX.Web.CoreComponents, only: [icon: 1, input: 1]

  @tones %{
    brand: "bg-brand-pale text-primary",
    accent: "bg-accent-pale text-secondary",
    warm: "bg-warm-pale text-warm-ink",
    ok: "bg-ok-pale text-success",
    danger: "bg-error/10 text-error",
    plain: "bg-base-200 text-muted"
  }

  @doc "The classes of a tone (icon tiles, chips)."
  def tone(name), do: Map.fetch!(@tones, name)

  @doc "An alert severity's tone: critical red, warning amber, info cyan."
  def severity_tone("critical"), do: :danger
  def severity_tone("warning"), do: :warm
  def severity_tone(_), do: :accent

  @doc "An alert state's tone: open amber, acknowledged cyan, resolved green."
  def state_tone("open"), do: :warm
  def state_tone("acknowledged"), do: :accent
  def state_tone(_), do: :ok

  @doc """
  The tone of a queue agent's status or live state: available green, on a call or ringing cyan,
  paused or resting amber, not reachable red, the rest (logged out, do not disturb) plain.
  """
  def agent_tone("available"), do: :ok
  def agent_tone(state) when state in ~w(on_call ringing), do: :accent
  def agent_tone(state) when state in ~w(paused wrapup), do: :warm
  def agent_tone("unreachable"), do: :danger
  def agent_tone(_), do: :plain

  @doc "An installation's health as `/health` tells it (`QPBX.Web.Health`): its tone and its name."
  def health_tone("ok"), do: :ok
  def health_tone("degraded"), do: :warm
  def health_tone(_), do: :danger

  def health_label("ok"), do: gettext("Healthy")
  def health_label("degraded"), do: gettext("Degraded")
  def health_label(_), do: gettext("Down")

  @doc "What a notification was about: raised (empty), repeated, back to normal."
  def event_label("resolved"), do: gettext("Back to normal")
  def event_label("repeated"), do: gettext("Repeated")
  def event_label(_), do: ""

  @doc "How a call in the call records ended, in words (its `disposition`)."
  def disposition_label("answered"), do: gettext("Answered")
  def disposition_label("busy"), do: gettext("Busy")
  def disposition_label("no_answer"), do: gettext("Not answered")
  def disposition_label(_), do: gettext("Failed")

  @doc """
  A destination class's name (`QPBX.Core.DestinationClass`, or its key looked up in `classes`);
  the names every platform starts with in the user's language.
  """
  def class_label(class, classes \\ [])
  def class_label(%{name: "Local"}, _), do: gettext("Local")
  def class_label(%{name: "Mobile"}, _), do: gettext("Mobile")
  def class_label(%{name: "International"}, _), do: gettext("International")
  def class_label(%{name: "Premium"}, _), do: gettext("Premium")
  def class_label(%{name: name}, _), do: name

  def class_label(key, classes),
    do: classes |> Enum.find(%{name: key}, &(&1.key == key)) |> class_label()

  @doc "A call direction's icon."
  def direction_icon("inbound"), do: "hero-phone-arrow-down-left"
  def direction_icon("outbound"), do: "hero-phone-arrow-up-right"
  def direction_icon(_), do: "hero-phone"

  @doc "How a test email went (`QPBX.Notify.send_test_email/3`'s result; nil: none sent yet)."
  attr :test, :any, required: true
  attr :to, :string, required: true

  def mail_test_result(assigns) do
    ~H"""
    <p :if={@test == :ok} id="test-ok" class="mt-4 text-sm text-success">
      <.icon name="hero-check-circle" class="size-4" />
      {gettext("Sent to %{email}.", email: @to)}
    </p>
    <p :if={match?({:error, _}, @test)} id="test-error" class="mt-4 text-sm text-error">
      <.icon name="hero-exclamation-triangle" class="size-4" />
      {gettext("Not sent: %{reason}", reason: elem(@test, 1))}
    </p>
    """
  end

  @doc "An import row's outcome (CSV or FreePBX import) as a coloured chip."
  attr :status, :atom, required: true, values: [:new, :exists, :partial, :skipped]

  def import_status(assigns) do
    ~H"""
    <.chip tone={import_tone(@status)}>{import_label(@status)}</.chip>
    """
  end

  defp import_tone(:new), do: :ok
  defp import_tone(:exists), do: :plain
  defp import_tone(:partial), do: :warm
  defp import_tone(:skipped), do: :danger

  defp import_label(:new), do: gettext("New")
  defp import_label(:exists), do: gettext("Already here")
  defp import_label(:partial), do: gettext("With notes")
  defp import_label(:skipped), do: gettext("Not imported")

  @doc "A MAC as people read it, `00:0B:82:12:34:56` (stored as 12 lowercase hex digits); nil: \"—\"."
  @spec mac(String.t() | nil) :: String.t()
  def mac(nil), do: "—"

  def mac(mac) do
    mac
    |> String.upcase()
    |> String.graphemes()
    |> Enum.chunk_every(2)
    |> Enum.map_join(":", &Enum.join/1)
  end

  @doc """
  `at` (UTC) as text in time zone `tz` (nil: the reader's company's, or the platform's), in the
  reader's way (`QPBX.Core.DateStyle`: `shape` is one of its shapes). A date or a time of day as
  it is; no time shows nothing.
  """
  def local_time(at, tz, shape \\ :datetime)
  def local_time(nil, _tz, _shape), do: ""

  def local_time(at, tz, shape) do
    text = QPBX.Core.DateStyle.text(at, tz, shape)

    # Kept left to right inside a right-to-left sentence (Unicode LRI ... PDI).
    if QPBX.Web.Locale.dir(Gettext.get_locale(QPBX.Web.Gettext)) == "rtl",
      do: "\u2066" <> text <> "\u2069",
      else: text
  end

  @doc "The choices of how dates and the clock read, for select inputs."
  def date_formats,
    do: [
      {gettext("Day/month/year (31/12/2026)"), "dmy"},
      {gettext("Month/day/year (12/31/2026)"), "mdy"},
      {gettext("Year-month-day (2026-12-31)"), "ymd"}
    ]

  def clocks, do: [{gettext("24 hours (16:30)"), "24"}, {gettext("12 hours (4:30 PM)"), "12"}]

  @doc "Seconds as minutes and seconds: 75 is \"1:15\"."
  def duration(seconds),
    do:
      "#{div(seconds, 60)}:#{seconds |> rem(60) |> Integer.to_string() |> String.pad_leading(2, "0")}"

  attr :name, :string, required: true
  attr :size, :atom, default: :md, values: [:sm, :md, :lg]
  attr :tone, :atom, default: :brand

  @doc "A rounded tile with the first letter of a name."
  def avatar(assigns) do
    ~H"""
    <span class={[
      "shrink-0 grid place-items-center font-semibold",
      tone(@tone),
      case @size do
        :sm -> "size-8 rounded-[8px] text-sm"
        :md -> "size-9 rounded-[8px]"
        :lg -> "size-12 rounded-[12px] text-xl"
      end
    ]}>
      {initial(@name)}
    </span>
    """
  end

  defp initial(name) when is_binary(name) and name != "",
    do: name |> String.first() |> String.upcase()

  defp initial(_), do: "?"

  attr :tone, :atom, default: :accent
  attr :rest, :global
  slot :inner_block, required: true

  @doc "A small coloured label: a plan, a role, a class, a feature, a state."
  def chip(assigns) do
    ~H"""
    <span class={["inline-block rounded-[6px] px-2 py-0.5 text-xs font-medium", tone(@tone)]} {@rest}>
      {render_slot(@inner_block)}
    </span>
    """
  end

  attr :title, :string, required: true
  attr :icon, :string, required: true
  attr :hint, :string, default: nil
  attr :class, :any, default: nil
  slot :inner_block, required: true

  @doc "A titled block in a form card: icon tile and title on one line, the hint under the title."
  def section(assigns) do
    ~H"""
    <section class={["py-5 first:pt-0 last:pb-0", @class]}>
      <div class="mb-4">
        <div class="flex items-center gap-3">
          <div class={["size-8 shrink-0 rounded-[8px] grid place-items-center", tone(:accent)]}>
            <.icon name={@icon} class="size-4" />
          </div>
          <h2 class="font-semibold">{@title}</h2>
        </div>
        <p :if={@hint} class="mt-1 ps-11 text-sm text-muted">{@hint}</p>
      </div>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :title, :string, required: true
  attr :icon, :string, required: true
  attr :hint, :string, default: nil
  slot :inner_block, required: true

  @doc "A group inside a section: a small icon and title, no tile."
  def field_group(assigns) do
    ~H"""
    <div class="pt-4 first:pt-0">
      <h3 class="flex items-center gap-2 mb-2 text-sm font-semibold text-secondary">
        <.icon name={@icon} class="size-4" />{@title}
      </h3>
      <p :if={@hint} class="-mt-1 mb-2 text-xs text-muted">{@hint}</p>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  attr :range, :any, required: true, doc: "`{least, most}`"

  @doc "A number within limits."
  def range_input(assigns) do
    ~H"""
    <.input field={@field} type="number" min={elem(@range, 0)} max={elem(@range, 1)} label={@label} />
    """
  end

  attr :form, Phoenix.HTML.Form, required: true
  attr :sections, :list, required: true, doc: "`{title, icon, hint, [field: label]}` each"
  attr :range, :any, required: true, doc: "a field's `{least, most}`"
  slot :inner_block, doc: "sections of another kind, after them"

  @doc "A settings form's sections of numbers within limits."
  def range_sections(assigns) do
    ~H"""
    <div class="divide-y divide-base-300">
      <.section :for={{title, icon, hint, fields} <- @sections} title={title} icon={icon} hint={hint}>
        <div class="grid sm:grid-cols-2 lg:grid-cols-3 gap-x-4 items-end">
          <.range_input
            :for={{field, label} <- fields}
            field={@form[field]}
            range={@range.(field)}
            label={label}
          />
        </div>
      </.section>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :address, :string, default: nil, doc: "`@managed_by`; nil: not shown"
  attr :refusal, :string, default: nil, doc: "`@directory_refusal`; nil: not shown"

  attr :area, :string,
    default: "/platform",
    doc: "whose pages there: the platform's or a reseller's"

  @doc "In a cell of a directory: where what the page shows is changed (`LiveHelpers.managed/2`)."
  def directory_note(assigns) do
    ~H"""
    <p :if={@address} id="set-by-directory" class="alert alert-info text-sm mb-4">
      <span>
        {gettext("Set for all cells on their directory, and only read here. Change it there:")}
        <a href={@address <> @area} class="link" dir="ltr">{@address}</a>
      </span>
    </p>
    <div :if={@refusal} id="directory-refused" role="alert" class="alert alert-warning text-sm mb-4">
      <p>
        {gettext(
          "This cell refuses its directory's settings. Until it takes them, they can be changed here; then the directory's replace them. The reason:"
        )}
        <span class="block break-words" dir="ltr">{@refusal}</span>
      </p>
    </div>
    """
  end

  attr :row, :map, required: true
  attr :managed_by, :string, required: true

  @doc "Marks a row the cell had before it joined its directory, which has no such row."
  def cell_own(assigns) do
    ~H"""
    <.chip :if={@managed_by && !@row.from_directory}>{gettext("This cell's own")}</.chip>
    """
  end

  slot :inner_block, required: true

  @doc "The bar under a form's sections: its buttons."
  def form_actions(assigns) do
    ~H"""
    <div class="flex flex-wrap items-center gap-2 pt-5 mt-2 border-t border-base-300">
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :link, :map, default: nil, doc: "%{email, url}; nil: nothing shown"

  @doc "A new setup link, shown once to the admin who made it (it was emailed too)."
  def setup_link(assigns) do
    ~H"""
    <div
      :if={@link}
      class="rounded-[12px] border border-secondary/30 bg-accent-pale p-4 space-y-2"
      id="setup-link"
    >
      <p class="flex items-center gap-2 text-sm font-medium">
        <.icon name="hero-envelope" class="size-5 text-secondary" />
        {gettext("Setup link for %{email} (also emailed). It works once and expires in 48 hours:",
          email: @link.email
        )}
      </p>
      <code
        class="block break-all rounded-[8px] bg-base-100 border border-hairline p-2 text-xs"
        dir="ltr"
      >
        {@link.url}
      </code>
    </div>
    """
  end

  @doc "Recovery codes, shown once (sign-in after 2FA setup, My account)."
  attr :codes, :list, required: true

  def recovery_codes(assigns) do
    ~H"""
    <ol
      id="recovery-codes"
      dir="ltr"
      class="grid grid-cols-2 gap-x-6 gap-y-1.5 rounded-[10px] border border-hairline bg-base-200 p-4 font-mono text-sm list-decimal list-inside"
    >
      <li :for={c <- @codes}>{c}</li>
    </ol>
    """
  end
end
