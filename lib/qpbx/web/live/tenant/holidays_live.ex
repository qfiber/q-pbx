defmodule QPBX.Web.Tenant.HolidaysLive do
  @moduledoc """
  Tenant admin: holidays (`/app/holidays`), closed all day in every time condition that
  follows holidays. One day or a range of days.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core

  @impl true
  def mount(_params, _session, socket),
    do:
      {:ok,
       socket
       |> assign(
         page_title: gettext("Holidays"),
         form: to_form(Core.change_holiday(), as: :holiday)
       )
       |> load()}

  defp load(socket),
    do: assign(socket, holidays: Core.list_holidays(socket.assigns.current_scope))

  @impl true
  def handle_event("validate", %{"holiday" => params}, socket),
    do:
      {:noreply,
       assign(socket,
         form: to_form(Map.put(Core.change_holiday(params), :action, :validate), as: :holiday)
       )}

  def handle_event("add", %{"holiday" => params}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Core.create_holiday(scope, params, actor) do
      {:ok, h} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("%{name} added.", name: h.name))
         |> assign(form: to_form(Core.change_holiday(), as: :holiday))
         |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate), as: :holiday))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    {:ok, h} = Core.delete_holiday(scope, id, actor)
    {:noreply, socket |> put_flash(:info, gettext("%{name} removed.", name: h.name)) |> load()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      locale={@locale}
      current_account={@current_account}
      unread={assigns[:unread]}
      idle_timeout={@idle_timeout}
    >
      <.header>
        {gettext("Holidays")}
        <:subtitle>{gettext("Closed all day in time conditions that follow holidays.")}</:subtitle>
        <:actions>
          <.link navigate={~p"/app/time-conditions"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("Time conditions")}
          </.link>
        </:actions>
      </.header>

      <.form for={@form} id="holiday-form" phx-change="validate" phx-submit="add">
        <div class="grid sm:grid-cols-[2fr_1fr_1fr_auto] gap-x-4 items-end">
          <.input field={@form[:name]} label={gettext("Name")} required />
          <.input field={@form[:starts_on]} type="date" label={gettext("First day")} required />
          <.input field={@form[:ends_on]} type="date" label={gettext("Last day (optional)")} />
          <.button variant="primary" class="mb-2">{gettext("Add")}</.button>
        </div>
      </.form>

      <.live_component
        module={PagedTable}
        id="holidays"
        rows={@holidays}
        search={& &1.name}
        placeholder={gettext("Search holidays")}
        empty={gettext("No holidays yet.")}
      >
        <:col :let={h} label={gettext("Holiday")}><span class="font-semibold">{h.name}</span></:col>
        <:col :let={h} label={gettext("Days")}>
          <span dir="ltr">
            {h.starts_on}{if h.ends_on != h.starts_on, do: " – #{h.ends_on}"}
          </span>
        </:col>
        <:action :let={h}>
          <.link
            phx-click="delete"
            phx-value-id={h.id}
            id={"delete-#{h.id}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Remove %{name}?", name: h.name)}
          >
            <.icon name="hero-trash" class="size-4" /> {gettext("Remove")}
          </.link>
        </:action>
      </.live_component>
    </Layouts.app>
    """
  end
end
