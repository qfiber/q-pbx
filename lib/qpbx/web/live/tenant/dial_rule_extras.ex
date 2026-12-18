defmodule QPBX.Web.Tenant.DialRuleExtras do
  @moduledoc """
  The dial rules page's times and PINs (#88): the form's fields (a time condition the rule holds
  in; PINs, one `name pin` per line) and what a rule's row says about them.
  """
  use QPBX.Web, :html

  attr :form, :any, required: true
  attr :time_conditions, :list, required: true
  attr :pins, :string, default: ""

  def fields(assigns) do
    ~H"""
    <div class="grid sm:grid-cols-2 gap-x-4">
      <.input
        field={@form[:time_condition_id]}
        type="select"
        label={gettext("When")}
        prompt={gettext("At all times")}
        options={
          for tc <- @time_conditions, do: {gettext("While %{name} is open", name: tc.name), tc.id}
        }
      />
      <div>
        <.input
          type="textarea"
          name="rule[pins_text]"
          id="rule_pins_text"
          value={@pins}
          rows="2"
          dir="ltr"
          label={gettext("PINs to ask for (optional)")}
          placeholder={gettext("Dana 4831")}
          errors={Enum.map(@form[:pins].errors, &translate_error/1)}
        />
        <p class="text-xs text-muted -mt-1 mb-2">
          {gettext("One per line: who it is for, then 4 to 10 digits. Allowed numbers only.")}
        </p>
      </div>
    </div>
    """
  end

  @doc "`name pin` lines as the rule's PINs (a line without digits keeps its name, which fails)."
  def pins(text) when is_binary(text) do
    for line <- String.split(text, "\n"), line = String.trim(line), line != "" do
      case Regex.run(~r/\A(.*?)\s*(\d+)\z/u, line) do
        [_, name, pin] -> %{"name" => name, "pin" => pin}
        nil -> %{"name" => line}
      end
    end
  end

  def pins(_), do: []

  attr :rule, :any, required: true
  attr :time_conditions, :list, required: true

  def notes(assigns) do
    ~H"""
    <span :if={tc = Enum.find(@time_conditions, &(&1.id == @rule.time_condition_id))}>
      · {gettext("while %{name} is open", name: tc.name)}
    </span>
    <span :if={@rule.pins != []}>
      · {ngettext("asks for a PIN (1 person)", "asks for a PIN (%{count} people)", length(@rule.pins))}
    </span>
    """
  end
end
