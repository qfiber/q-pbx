defmodule QPBX.Web.Platform.SpecialNumberParts do
  @moduledoc "Special numbers of other countries, on the numbering page."
  use QPBX.Web, :html

  attr :rows, :list, required: true
  attr :form, Phoenix.HTML.Form, required: true
  attr :managed_by, :string, required: true

  def special(assigns) do
    ~H"""
    <.section
      title={gettext("Special numbers in other countries")}
      icon="hero-star"
      hint={
        gettext(
          "For organizations whose number format has another country code. They are sent to the carrier as dialled and count as calls at home. Without a list here, such an organization has none."
        )
      }
    >
      <.table :if={@rows != []} id="special" rows={@rows} row_id={&"special-#{&1.country_code}"}>
        <:col :let={s} label={gettext("Country code")}>
          <span class="font-semibold tabular-nums" dir="ltr">+{s.country_code}</span>
          <.cell_own row={s} managed_by={@managed_by} />
        </:col>
        <:col :let={s} label={gettext("Special numbers")}>
          <span class="text-sm" dir="ltr">{Enum.join(s.numbers, ", ")}</span>
        </:col>
        <:action :let={s} :if={!@managed_by}>
          <.link
            phx-click="delete_special"
            phx-value-id={s.id}
            id={"delete-special-#{s.country_code}"}
            class="btn btn-ghost btn-xs text-error"
          >
            <.icon name="hero-trash" class="size-4" /> {gettext("Remove")}
          </.link>
        </:action>
      </.table>
      <.form
        :if={!@managed_by}
        for={@form}
        id="special-form"
        phx-change="validate_special"
        phx-submit="save_special"
        class="mt-4"
      >
        <div class="grid sm:grid-cols-[8rem_1fr_auto] gap-x-4 items-end">
          <.input
            field={@form[:country_code]}
            label={gettext("Country code")}
            dir="ltr"
            inputmode="numeric"
            required
          />
          <.input
            name="special[numbers_text]"
            id="special_numbers_text"
            value={@form.params["numbers_text"]}
            label={gettext("Special numbers, comma-separated (X: any digit, e.g. 1XX, *XXXX)")}
            dir="ltr"
            errors={Enum.map(@form[:numbers].errors, &translate_error/1)}
          />
          <.button variant="primary" class="mb-2">{gettext("Save")}</.button>
        </div>
      </.form>
    </.section>
    """
  end
end
