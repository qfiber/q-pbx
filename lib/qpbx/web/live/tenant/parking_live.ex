defmodule QPBX.Web.Tenant.ParkingLive do
  @moduledoc """
  Tenant admin: call parking (`/app/parking`). The calls parked now (kept up to date from call
  events), and the settings: on or off, the number to transfer to, the slots, how long a call
  waits before it rings whoever parked it.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Telephony}
  alias QPBX.Events.CallEvent

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: QPBX.Events.subscribe(CallEvent)
    scope = socket.assigns.current_scope
    lot = Core.parking(scope)

    {:ok,
     assign(socket,
       page_title: gettext("Call parking"),
       lot: lot,
       form: to_form(Core.change_parking(lot)),
       parked: Telephony.parked_calls(scope)
     )}
  end

  @impl true
  def handle_info({:event, %CallEvent{tenant_id: tid, type: t}}, socket)
      when t in ["parked", "retrieved", "ended"] do
    if tid == socket.assigns.current_scope.tenant_id,
      do:
        {:noreply, assign(socket, parked: Telephony.parked_calls(socket.assigns.current_scope))},
      else: {:noreply, socket}
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  @impl true
  def handle_event("validate", %{"parking_lot" => attrs}, socket),
    do:
      {:noreply,
       assign(socket,
         form:
           to_form(Map.put(Core.change_parking(socket.assigns.lot, attrs), :action, :validate))
       )}

  def handle_event("save", %{"parking_lot" => attrs}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Core.save_parking(scope, attrs, actor) do
      {:ok, lot} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Call parking saved. Phones use it on the next call."))
         |> assign(lot: lot, form: to_form(Core.change_parking(lot)))}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate)))}
    end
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
        {gettext("Call parking")}
        <:subtitle>
          {gettext(
            "Transfer a call to %{number} to park it in a free slot, or to a slot directly; dial the slot from any phone to take it.",
            number: @lot.number
          )}
        </:subtitle>
      </.header>

      <section id="parked" class="space-y-2">
        <h2 class="font-semibold">{gettext("Parked now")}</h2>
        <.live_component
          module={PagedTable}
          id="parked-calls"
          rows={@parked}
          empty={gettext("No calls are parked.")}
        >
          <:col :let={p} label={gettext("Slot")}>
            <span class="font-mono font-semibold" dir="ltr">{p.slot}</span>
          </:col>
          <:col :let={p} label={gettext("Caller")}><span dir="ltr">{p.caller}</span></:col>
          <:col :let={p} label={gettext("Parked by")}><span dir="ltr">{p.parker || "—"}</span></:col>
          <:col :let={p} label={gettext("Since")}>{Calendar.strftime(p.since, "%H:%M:%S")} UTC</:col>
        </.live_component>
      </section>

      <.form for={@form} id="parking-form" phx-change="validate" phx-submit="save">
        <.section
          title={gettext("Settings")}
          icon="hero-pause-circle"
          hint={
            gettext(
              "Slots are short numbers like extensions; a phone key watching a slot lights while a call is parked there."
            )
          }
        >
          <.input field={@form[:enabled]} type="checkbox" label={gettext("Call parking on")} />
          <div class="grid sm:grid-cols-2 lg:grid-cols-4 gap-x-4">
            <.input
              field={@form[:number]}
              label={gettext("Park number")}
              inputmode="numeric"
              dir="ltr"
            />
            <.input field={@form[:first_slot]} type="number" label={gettext("First slot")} />
            <.input field={@form[:slots]} type="number" min="1" max="50" label={gettext("Slots")} />
            <.input
              field={@form[:timeout_seconds]}
              type="number"
              min="10"
              max="600"
              label={gettext("Back to who parked it after (seconds)")}
            />
          </div>
        </.section>
        <.form_actions>
          <.button variant="primary">{gettext("Save")}</.button>
        </.form_actions>
      </.form>
    </Layouts.app>
    """
  end
end
