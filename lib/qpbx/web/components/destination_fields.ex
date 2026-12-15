defmodule QPBX.Web.DestinationFields do
  @moduledoc """
  The destination picker (`QPBX.Core.Destination`) for any form: every kind, then only the
  field that kind needs (an extension, a ring group, a time condition, an IVR menu, an
  announcement, an AI voice agent, a number to dial, a fax box, a conference room or a call queue). A kind with nothing to pick yet says so and links to where one is made. Used by
  numbers, incoming rules, ring groups, queues, time conditions, IVR menus and announcements (`choices/1` loads
  their lists); the form's change event must redraw it.
  """
  use Phoenix.Component
  use Gettext, backend: QPBX.Web.Gettext
  use QPBX.Web, :verified_routes
  import QPBX.Web.CoreComponents, only: [input: 1, translate_error: 1]

  @doc "The tenant's records the picker offers, to assign on a page (`extensions`, `ring_groups`, ...)."
  def choices(scope) do
    [
      extensions: QPBX.Core.list_extensions(scope),
      ring_groups: QPBX.Core.list_ring_groups(scope),
      time_conditions: QPBX.Core.list_time_conditions(scope),
      ivrs: QPBX.Core.list_ivrs(scope),
      announcements: QPBX.Core.list_announcements(scope),
      voice_agents: QPBX.Core.list_voice_agents(scope),
      fax_boxes: QPBX.Core.list_fax_boxes(scope),
      conferences: QPBX.Core.list_conferences(scope),
      queues: QPBX.Core.list_queues(scope)
    ]
  end

  attr :form, :any, required: true

  attr :prefix, :string,
    default: "destination",
    doc: ~s(fields are "<prefix>_type", "_id", "_number")

  attr :label, :string, required: true
  attr :extensions, :list, default: []
  attr :ring_groups, :list, default: []
  attr :time_conditions, :list, default: []
  attr :ivrs, :list, default: []
  attr :announcements, :list, default: []
  attr :voice_agents, :list, default: []
  attr :fax_boxes, :list, default: []
  attr :conferences, :list, default: []
  attr :queues, :list, default: []
  attr :nowhere, :string, default: nil, doc: "the label for no destination"

  def fields(assigns) do
    # An empty prefix: plain type, id and number fields (an IVR option).
    name = fn part ->
      String.to_existing_atom(
        if assigns.prefix == "", do: part, else: "#{assigns.prefix}_#{part}"
      )
    end

    assigns =
      assign(assigns,
        t: name.("type"),
        i: name.("id"),
        n: name.("number"),
        type: assigns.form |> Phoenix.HTML.Form.input_value(name.("type")) |> to_string()
      )

    assigns = assign(assigns, picker: picker(assigns))

    ~H"""
    <.input
      field={@form[@t]}
      type="select"
      label={@label}
      options={[{@nowhere || gettext("Nowhere (refused)"), ""} | kinds()]}
    />
    <%= if @picker do %>
      <% {label, records, empty, create} = @picker %>
      <.input
        :if={records != []}
        field={@form[@i]}
        type="select"
        label={label}
        prompt={gettext("Choose")}
        options={records}
      />
      <div :if={records == []} class="fieldset mb-2">
        <span class="label mb-1">{label}</span>
        <p class="text-sm text-base-content/70">
          {empty}
          <.link navigate={create} class="link link-primary">{gettext("Create one")}</.link>
        </p>
        <p
          :for={msg <- Enum.map(@form[@i].errors, &translate_error/1)}
          class="text-error text-sm"
        >
          {msg}
        </p>
      </div>
    <% end %>
    <.input
      :if={@type == "external"}
      field={@form[@n]}
      label={gettext("Outside number")}
      dir="ltr"
    />
    """
  end

  # The record list for kinds that point at one: label, options, what to say when there are
  # none yet (every kind is always offered, so callers learn what exists), where to make one.
  defp picker(%{type: type} = a) when type in ~w(extension voicemail),
    do:
      {gettext("Extension"), Enum.map(a.extensions, &{"#{&1.number} #{&1.name}", &1.id}),
       gettext("No extensions yet."), ~p"/app/extensions"}

  defp picker(%{type: "ring_group"} = a),
    do:
      {gettext("Ring group"), Enum.map(a.ring_groups, &{&1.name, &1.id}),
       gettext("No ring groups yet."), ~p"/app/ring-groups/new"}

  defp picker(%{type: "time_condition"} = a),
    do:
      {gettext("Time condition"), Enum.map(a.time_conditions, &{&1.name, &1.id}),
       gettext("No time conditions yet."), ~p"/app/time-conditions/new"}

  defp picker(%{type: "ivr"} = a),
    do:
      {gettext("IVR menu"), Enum.map(a.ivrs, &{&1.name, &1.id}),
       gettext("No other IVR menu yet."), ~p"/app/ivrs/new"}

  defp picker(%{type: "announcement"} = a),
    do:
      {gettext("Announcement"), Enum.map(a.announcements, &{&1.name, &1.id}),
       gettext("No other announcement yet."), ~p"/app/announcements/new"}

  defp picker(%{type: "voice_agent"} = a),
    do:
      {gettext("AI voice agent"), Enum.map(a.voice_agents, &{&1.name, &1.id}),
       gettext("No AI voice agents yet."), ~p"/app/voice-agents/new"}

  defp picker(%{type: "fax_box"} = a),
    do:
      {gettext("Fax box"), Enum.map(a.fax_boxes, &{&1.name, &1.id}), gettext("No fax boxes yet."),
       ~p"/app/fax-boxes"}

  defp picker(%{type: "queue"} = a),
    do:
      {gettext("Queue"), Enum.map(a.queues, &{&1.name, &1.id}), gettext("No queues yet."),
       ~p"/app/queues/new"}

  defp picker(%{type: "conference"} = a),
    do:
      {gettext("Conference room"), Enum.map(a.conferences, &{&1.name, &1.id}),
       gettext("No conference rooms yet."), ~p"/app/conferences/new"}

  defp picker(_), do: nil

  @doc "The destination kinds with their labels, for a select or to name a kind."
  def kinds do
    [
      {gettext("An extension"), "extension"},
      {gettext("Straight to an extension's voicemail"), "voicemail"},
      {gettext("A ring group"), "ring_group"},
      {gettext("A queue"), "queue"},
      {gettext("A time condition"), "time_condition"},
      {gettext("An IVR menu"), "ivr"},
      {gettext("An announcement, then somewhere else"), "announcement"},
      {gettext("An AI voice agent"), "voice_agent"},
      {gettext("A fax box (received as a fax)"), "fax_box"},
      {gettext("A conference room"), "conference"},
      {gettext("An outside number"), "external"},
      {gettext("Hang up"), "hangup"}
    ]
  end
end
