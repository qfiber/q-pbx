defmodule QPBX.Web.NumberRuleFields do
  @moduledoc """
  The number format form (country code, prefixes, area code, special numbers), shared by the
  platform's default and a tenant's own copy. The two list fields are typed as comma-separated
  text: `to_form/1` fills the text from the changeset, `params/1` turns it back into lists.
  """
  use Phoenix.Component
  use Gettext, backend: QPBX.Web.Gettext
  import QPBX.Web.CoreComponents, only: [input: 1, translate_error: 1]
  alias QPBX.Web.NumberInput

  @doc "A number rule changeset as a form named `rule`, with the list fields as text."
  def to_form(cs) do
    intl = Ecto.Changeset.get_field(cs, :international_prefixes) || []
    special = Ecto.Changeset.get_field(cs, :special_numbers) || []

    cs
    |> Phoenix.Component.to_form(as: :rule)
    |> Map.update!(:params, fn p ->
      p
      |> Map.put_new("international_text", Enum.join(intl, ", "))
      |> Map.put_new("special_text", Enum.join(special, ", "))
    end)
  end

  @doc "Submitted `rule` params with the text fields split into the lists Core expects."
  def params(params) do
    params
    |> Map.put("international_prefixes", NumberInput.split(params["international_text"]))
    |> Map.put("special_numbers", NumberInput.split(params["special_text"]))
  end

  attr :form, Phoenix.HTML.Form, required: true
  attr :special, :boolean, default: true, doc: "special numbers editable (the platform's page)"

  def fields(assigns) do
    ~H"""
    <div class="grid sm:grid-cols-2 gap-x-4">
      <.input
        field={@form[:country_code]}
        label={gettext("Country code (e.g. 972)")}
        dir="ltr"
        required
      />
      <.input field={@form[:national_prefix]} label={gettext("National prefix (e.g. 0)")} dir="ltr" />
      <.input
        name="rule[international_text]"
        id="rule_international_text"
        value={@form.params["international_text"]}
        label={gettext("International prefixes, comma-separated (e.g. 00, 012, 013)")}
        dir="ltr"
        errors={Enum.map(@form[:international_prefixes].errors, &translate_error/1)}
      />
      <.input
        field={@form[:area_code]}
        label={gettext("Area code for short local numbers (optional, e.g. 2)")}
        dir="ltr"
      />
      <.input
        :if={@special}
        name="rule[special_text]"
        id="rule_special_text"
        value={@form.params["special_text"]}
        label={
          gettext(
            "Special numbers, sent to the carrier as dialled (X: any digit, e.g. 1XX, *XXXX, 1700XXXXXX)"
          )
        }
        dir="ltr"
        errors={Enum.map(@form[:special_numbers].errors, &translate_error/1)}
      />
      <p :if={!@special} id="rule-special" class="text-sm text-muted sm:col-span-2" dir="ltr">
        {gettext("Special numbers (set by the platform): %{list}",
          list: Enum.join(@form.data.special_numbers || [], ", ")
        )}
      </p>
    </div>
    """
  end
end
