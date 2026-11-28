defmodule QPBX.Web.DestinationFields do
  @moduledoc """
  The destination picker (`QPBX.Core.Destination`) for any form: a kind, then only the field
  that kind needs (an extension, a ring group, a time condition, or a number to dial). Used by numbers and ring
  groups; IVRs and time conditions reuse it. The form's change event must redraw it.
  """
  use Phoenix.Component
  use Gettext, backend: QPBX.Web.Gettext
  import QPBX.Web.CoreComponents, only: [input: 1]

  attr :form, :any, required: true

  attr :prefix, :string,
    default: "destination",
    doc: ~s(fields are "<prefix>_type", "_id", "_number")

  attr :label, :string, required: true
  attr :extensions, :list, default: []
  attr :ring_groups, :list, default: []
  attr :time_conditions, :list, default: []
  attr :nowhere, :string, default: nil, doc: "the label for no destination"

  def fields(assigns) do
    p = assigns.prefix

    assigns =
      assign(assigns,
        t: String.to_existing_atom(p <> "_type"),
        i: String.to_existing_atom(p <> "_id"),
        n: String.to_existing_atom(p <> "_number"),
        type:
          assigns.form
          |> Phoenix.HTML.Form.input_value(String.to_existing_atom(p <> "_type"))
          |> to_string()
      )

    ~H"""
    <.input
      field={@form[@t]}
      type="select"
      label={@label}
      options={[
        {@nowhere || gettext("Nowhere (refused)"), ""} | kinds(@ring_groups, @time_conditions)
      ]}
    />
    <.input
      :if={@type in ~w(extension voicemail)}
      field={@form[@i]}
      type="select"
      label={gettext("Extension")}
      prompt={gettext("Choose")}
      options={Enum.map(@extensions, &{"#{&1.number} #{&1.name}", &1.id})}
    />
    <.input
      :if={@type == "ring_group"}
      field={@form[@i]}
      type="select"
      label={gettext("Ring group")}
      prompt={gettext("Choose")}
      options={Enum.map(@ring_groups, &{&1.name, &1.id})}
    />
    <.input
      :if={@type == "time_condition"}
      field={@form[@i]}
      type="select"
      label={gettext("Time condition")}
      prompt={gettext("Choose")}
      options={Enum.map(@time_conditions, &{&1.name, &1.id})}
    />
    <.input
      :if={@type == "external"}
      field={@form[@n]}
      label={gettext("Outside number")}
      dir="ltr"
    />
    """
  end

  defp kinds(ring_groups, time_conditions) do
    [
      {gettext("An extension"), "extension"},
      {gettext("Straight to an extension's voicemail"), "voicemail"},
      ring_groups != [] && {gettext("A ring group"), "ring_group"},
      time_conditions != [] && {gettext("A time condition"), "time_condition"},
      {gettext("An outside number"), "external"},
      {gettext("Hang up"), "hangup"}
    ]
    |> Enum.filter(& &1)
  end
end
