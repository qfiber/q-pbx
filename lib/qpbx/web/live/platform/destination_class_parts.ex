defmodule QPBX.Web.Platform.DestinationClassParts do
  @moduledoc "The kinds of numbers on the numbering page: the list, and one form to add or edit."
  use QPBX.Web, :html

  attr :kinds, :list, required: true
  attr :form, Phoenix.HTML.Form, required: true
  attr :managed_by, :string, required: true

  def kinds(assigns) do
    ~H"""
    <.section
      title={gettext("Kinds of numbers")}
      icon="hero-tag"
      hint={
        gettext(
          "What plans allow or refuse, and cap the minutes of. From cheap to costly: when several numbers ring at once, the costliest counts."
        )
      }
    >
      <.table id="kinds" rows={@kinds} row_id={&"kind-#{&1.key}"}>
        <:col :let={k} label={gettext("Kind")}>
          <span class="font-semibold">{class_label(k)}</span>
          <.cell_own row={k} managed_by={@managed_by} />
          <span class="block text-xs text-muted" dir="ltr">{k.key}</span>
        </:col>
        <:col :let={k} label={gettext("Order")}>{k.position}</:col>
        <:col :let={k} label={gettext("Used for")}>
          <div class="flex flex-wrap gap-1">
            <.chip :if={k.risky} tone={:warm}>{gettext("Fraud protection")}</.chip>
            <.chip :if={k.in_new_plans}>{gettext("New plans")}</.chip>
            <.chip :if={k.home} tone={:accent}>{gettext("Other numbers at home")}</.chip>
            <.chip :if={k.abroad} tone={:accent}>{gettext("Other numbers abroad")}</.chip>
          </div>
        </:col>
        <:action :let={k} :if={!@managed_by}>
          <.link
            phx-click="edit_kind"
            phx-value-id={k.id}
            id={"edit-kind-#{k.key}"}
            class="btn btn-ghost btn-xs"
          >
            <.icon name="hero-pencil-square" class="size-4" /> {gettext("Edit")}
          </.link>
        </:action>
        <:action :let={k} :if={!@managed_by}>
          <.link
            phx-click="delete_kind"
            phx-value-id={k.id}
            id={"delete-kind-#{k.key}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Delete %{name}?", name: class_label(k))}
          >
            <.icon name="hero-trash" class="size-4" /> {gettext("Delete")}
          </.link>
        </:action>
      </.table>

      <.form
        :if={!@managed_by}
        for={@form}
        id="kind-form"
        phx-change="validate_kind"
        phx-submit="save_kind"
        class="mt-4"
      >
        <div class="grid sm:grid-cols-3 gap-x-4">
          <.input field={@form[:name]} label={gettext("Name")} required />
          <.input
            field={@form[:key]}
            label={gettext("Code for the API (e.g. satellite)")}
            dir="ltr"
            readonly={@form.data.id != nil}
            required
          />
          <.input
            field={@form[:position]}
            type="number"
            min="0"
            label={gettext("Order, cheap to costly")}
          />
        </div>
        <div class="grid sm:grid-cols-2 gap-x-4">
          <.input
            field={@form[:risky]}
            type="checkbox"
            label={gettext("Watched and blocked by fraud protection")}
          />
          <.input
            field={@form[:in_new_plans]}
            type="checkbox"
            label={gettext("Allowed in new plans")}
          />
          <.input
            field={@form[:home]}
            type="checkbox"
            label={gettext("For numbers at home that match no prefix")}
          />
          <.input
            field={@form[:abroad]}
            type="checkbox"
            label={gettext("For numbers abroad that match no prefix")}
          />
        </div>
        <div class="flex gap-2">
          <.button variant="primary">
            {if @form.data.id, do: gettext("Save"), else: gettext("Add")}
          </.button>
          <.link :if={@form.data.id} phx-click="new_kind" id="new-kind" class="btn btn-ghost">
            {gettext("Cancel")}
          </.link>
        </div>
      </.form>
    </.section>
    """
  end
end
