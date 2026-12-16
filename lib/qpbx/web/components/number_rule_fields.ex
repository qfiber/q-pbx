defmodule QPBX.Web.NumberRuleFields do
  @moduledoc """
  The number format form (country code, prefixes, area code, special numbers), shared by the
  platform's default and a tenant's own copy (`tenant_form/1`, whole, on the tenant's page and the
  platform's page about it; only the platform's has the country). The two list fields are typed as comma-separated
  text: `to_form/1` fills the text from the changeset, `params/1` turns it back into lists.
  Choosing a country sends `pick_country`, answered with `picked/2`: the form filled for it, not
  saved yet.
  """
  use Phoenix.Component
  use Gettext, backend: QPBX.Web.Gettext
  import QPBX.Web.CoreComponents, only: [button: 1, input: 1, translate_error: 1]
  import QPBX.Web.UI, only: [section: 1, form_actions: 1]
  alias QPBX.Core
  alias QPBX.Core.Countries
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

  @doc "The form of a saved rule filled with a country's format (`pick_country`'s params)."
  def picked(rule, %{"rule" => %{"country" => code}}) do
    __MODULE__.to_form(Core.change_number_rule(rule, Core.number_format_of(code) || %{}))
  end

  defp countries(codes), do: codes |> Enum.map(&{name(&1), &1}) |> Enum.sort()

  attr :form, Phoenix.HTML.Form, required: true
  attr :special, :boolean, default: true, doc: "special numbers editable (the platform's default)"
  attr :country, :boolean, default: true, doc: "the country editable (the platform's pages)"

  def fields(assigns) do
    ~H"""
    <div class="grid sm:grid-cols-2 gap-x-4">
      <div :if={@country} class="sm:col-span-2">
        <.input
          name="rule[country]"
          id="rule_country"
          type="select"
          value=""
          label={gettext("Fill in for a country")}
          prompt={gettext("Choose")}
          options={countries(Countries.codes())}
          phx-change="pick_country"
        />
      </div>
      <p :if={!@country} id="rule-country" class="text-sm text-muted sm:col-span-2">
        {gettext("Country code %{code}, set by the platform.",
          code: "\u2066+#{@form.data.country_code}\u2069"
        )}
      </p>
      <.input
        :if={@country}
        field={@form[:country_code]}
        label={gettext("Country code (e.g. 44)")}
        dir="ltr"
        required
      />
      <.input field={@form[:national_prefix]} label={gettext("National prefix (e.g. 0)")} dir="ltr" />
      <.input
        name="rule[international_text]"
        id="rule_international_text"
        value={@form.params["international_text"]}
        label={gettext("International prefixes, comma-separated (e.g. 00, 011)")}
        dir="ltr"
        errors={Enum.map(@form[:international_prefixes].errors, &translate_error/1)}
      />
      <.input
        field={@form[:area_code]}
        label={gettext("Area code for short local numbers (optional, e.g. 20)")}
        dir="ltr"
      />
      <.input
        :if={@special}
        name="rule[special_text]"
        id="rule_special_text"
        value={@form.params["special_text"]}
        label={
          gettext("Special numbers, sent to the carrier as dialled (X: any digit, e.g. 1XX, *XXXX)")
        }
        dir="ltr"
        errors={Enum.map(@form[:special_numbers].errors, &translate_error/1)}
      />
      <.input
        field={@form[:ring_tone]}
        type="select"
        label={gettext("Ring tone callers hear")}
        prompt={gettext("The country code's")}
        options={countries(Countries.with_tone())}
      />
      <p :if={!@special} id="rule-special" class="text-sm text-muted sm:col-span-2" dir="ltr">
        {gettext("Special numbers (set by the platform): %{list}",
          list: Enum.join(@form.data.special_numbers || [], ", ")
        )}
      </p>
    </div>
    """
  end

  attr :form, Phoenix.HTML.Form, required: true
  attr :country, :boolean, required: true
  attr :reset, :boolean, required: true, doc: "whether it can go back to the platform's default"

  @doc "A tenant's number format: events `save`, `reset` and (with `country`) `pick_country`."
  def tenant_form(assigns) do
    ~H"""
    <.form for={@form} id="number-format-form" phx-submit="save">
      <.section
        title={gettext("How your numbers are written")}
        icon="hero-hashtag"
        hint={gettext("Used to read numbers typed the local way, like 020 7946 0123.")}
      >
        <.fields form={@form} special={false} country={@country} />
      </.section>
      <.form_actions>
        <.button variant="primary">{gettext("Save")}</.button>
        <.button
          :if={@reset}
          type="button"
          phx-click="reset"
          id="reset-format"
          class="btn btn-ghost"
          data-confirm={gettext("Go back to the platform's default?")}
        >
          {gettext("Use the platform default")}
        </.button>
      </.form_actions>
    </.form>
    """
  end

  defp name("AE"), do: gettext("United Arab Emirates")
  defp name("AT"), do: gettext("Austria")
  defp name("AU"), do: gettext("Australia")
  defp name("BE"), do: gettext("Belgium")
  defp name("CA"), do: gettext("Canada")
  defp name("CH"), do: gettext("Switzerland")
  defp name("CN"), do: gettext("China")
  defp name("CY"), do: gettext("Cyprus")
  defp name("CZ"), do: gettext("Czechia")
  defp name("DE"), do: gettext("Germany")
  defp name("DK"), do: gettext("Denmark")
  defp name("DZ"), do: gettext("Algeria")
  defp name("EG"), do: gettext("Egypt")
  defp name("ES"), do: gettext("Spain")
  defp name("FI"), do: gettext("Finland")
  defp name("FR"), do: gettext("France")
  defp name("GB"), do: gettext("United Kingdom")
  defp name("GR"), do: gettext("Greece")
  defp name("HK"), do: gettext("Hong Kong")
  defp name("HU"), do: gettext("Hungary")
  defp name("IE"), do: gettext("Ireland")
  defp name("IL"), do: gettext("Israel")
  defp name("IN"), do: gettext("India")
  defp name("IT"), do: gettext("Italy")
  defp name("JO"), do: gettext("Jordan")
  defp name("JP"), do: gettext("Japan")
  defp name("KR"), do: gettext("South Korea")
  defp name("NL"), do: gettext("Netherlands")
  defp name("NO"), do: gettext("Norway")
  defp name("NZ"), do: gettext("New Zealand")
  defp name("PK"), do: gettext("Pakistan")
  defp name("PL"), do: gettext("Poland")
  defp name("PS"), do: gettext("Palestine")
  defp name("PT"), do: gettext("Portugal")
  defp name("RO"), do: gettext("Romania")
  defp name("RS"), do: gettext("Serbia")
  defp name("RU"), do: gettext("Russia")
  defp name("SA"), do: gettext("Saudi Arabia")
  defp name("SE"), do: gettext("Sweden")
  defp name("TR"), do: gettext("Türkiye")
  defp name("US"), do: gettext("United States")
  defp name("ZA"), do: gettext("South Africa")
end
