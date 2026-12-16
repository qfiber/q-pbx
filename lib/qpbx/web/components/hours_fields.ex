defmodule QPBX.Web.HoursFields do
  @moduledoc """
  Weekly open hours in a form (`QPBX.Core.TimeCondition.Rule`s in the record's `rules`): rows of
  days, from and to, added and removed; a time condition's and Reach's calling hours. `params/1`
  tidies what the form sends.
  """
  use Phoenix.Component
  use Gettext, backend: QPBX.Web.Gettext
  import QPBX.Web.CoreComponents, only: [icon: 1, input: 1, translate_error: 1]
  alias Phoenix.LiveView.JS

  @days [{1, "Mon"}, {2, "Tue"}, {3, "Wed"}, {4, "Thu"}, {5, "Fri"}, {6, "Sat"}, {7, "Sun"}]

  @doc "The form's params: day checkboxes send an empty value for none."
  def params(params) do
    rules =
      Map.new(params["rules"] || %{}, fn {k, r} ->
        {k, Map.update(r, "days", [], &Enum.reject(&1, fn d -> d == "" end))}
      end)

    Map.put(params, "rules", rules)
  end

  attr :form, Phoenix.HTML.Form, required: true

  def fields(assigns) do
    assigns = assign(assigns, days: @days)

    ~H"""
    <p
      :for={msg <- Enum.map(@form[:rules].errors, &translate_error/1)}
      class="text-error text-sm"
    >
      {msg}
    </p>
    <.inputs_for :let={r} field={@form[:rules]}>
      <input type="hidden" name={@form.name <> "[rules_sort][]"} value={r.index} />
      <div class="flex flex-wrap gap-x-4 gap-y-2 items-end border-b border-base-200 pb-3 mb-3">
        <fieldset class="fieldset">
          <legend class="fieldset-legend">{gettext("Days")}</legend>
          <div class="flex flex-wrap gap-2">
            <input type="hidden" name={r[:days].name <> "[]"} value="" />
            <label :for={{n, label} <- @days} class="label cursor-pointer gap-1">
              <input
                type="checkbox"
                name={r[:days].name <> "[]"}
                value={n}
                checked={n in day_values(r[:days].value)}
                class="checkbox checkbox-sm"
              />
              {day_label(label)}
            </label>
          </div>
          <p
            :for={msg <- Enum.map(r[:days].errors, &translate_error/1)}
            class="text-error text-sm"
          >
            {msg}
          </p>
        </fieldset>
        <div class="w-28">
          <.input field={r[:from]} type="time" label={gettext("From")} />
        </div>
        <div class="w-28"><.input field={r[:to]} type="time" label={gettext("To")} /></div>
        <label class="label cursor-pointer gap-2 mb-2">
          <input
            type="checkbox"
            name={@form.name <> "[rules_drop][]"}
            value={r.index}
            class="checkbox checkbox-sm"
          />
          {gettext("Remove")}
        </label>
      </div>
    </.inputs_for>
    <input type="hidden" name={@form.name <> "[rules_drop][]"} />
    <button
      type="button"
      name={@form.name <> "[rules_sort][]"}
      value="new"
      phx-click={JS.dispatch("change")}
      class="btn btn-sm"
      id="add-rule"
    >
      <.icon name="hero-plus" class="size-4" /> {gettext("Add hours")}
    </button>
    """
  end

  defp day_values(v), do: Enum.map(v || [], &to_int/1)
  defp to_int(n) when is_integer(n), do: n
  defp to_int(""), do: nil
  defp to_int(s), do: String.to_integer(s)

  defp day_label("Mon"), do: gettext("Mon")
  defp day_label("Tue"), do: gettext("Tue")
  defp day_label("Wed"), do: gettext("Wed")
  defp day_label("Thu"), do: gettext("Thu")
  defp day_label("Fri"), do: gettext("Fri")
  defp day_label("Sat"), do: gettext("Sat")
  defp day_label("Sun"), do: gettext("Sun")
end
