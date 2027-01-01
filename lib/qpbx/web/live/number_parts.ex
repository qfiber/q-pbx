defmodule QPBX.Web.NumberParts do
  @moduledoc "Who has a phone number, chosen in a list: on the platform's and a reseller's Numbers pages (the `assign` event)."
  use QPBX.Web, :html

  attr :did, :any, required: true
  attr :tenants, :list, required: true
  attr :resellers, :list, default: [], doc: "the platform's page: their pools"

  def owner(assigns) do
    ~H"""
    <span :if={@did.alias_of_id}>
      {Enum.find_value(@tenants, "—", &(&1.id == @did.tenant_id && &1.name))}
    </span>
    <form :if={!@did.alias_of_id} phx-change="assign" phx-value-id={@did.id} id={"assign-#{@did.id}"}>
      <select name="tenant_id" class="select select-sm" aria-label={gettext("Organization")}>
        <option value="">{gettext("Not assigned")}</option>
        <optgroup :if={@resellers != []} label={gettext("Resellers")}>
          <option
            :for={r <- @resellers}
            value={"reseller:" <> r.id}
            selected={is_nil(@did.tenant_id) and r.id == @did.reseller_id}
          >
            {r.name}
          </option>
        </optgroup>
        <optgroup label={gettext("Organizations")}>
          <option :for={t <- @tenants} value={t.id} selected={t.id == @did.tenant_id}>
            {t.name}
          </option>
        </optgroup>
      </select>
    </form>
    """
  end

  @doc "The page after the `assign` event: saved, or why not."
  def assigned({:ok, _}, socket),
    do: Phoenix.LiveView.put_flash(socket, :info, gettext("Saved."))

  def assigned({:error, %Ecto.Changeset{errors: [{_, error} | _]}}, socket),
    do: Phoenix.LiveView.put_flash(socket, :error, translate_error(error))

  def assigned({:error, :moving}, socket), do: QPBX.Web.LiveHelpers.not_saved(socket)

  def assigned({:error, :backup_number}, socket),
    do:
      Phoenix.LiveView.put_flash(
        socket,
        :error,
        gettext("A backup number goes where its main number goes.")
      )
end
