defmodule QPBX.Web.Tenant.ConferencesLive do
  @moduledoc """
  Tenant admin: conference rooms. The list (`/app/conferences`), a new one and one to edit on
  their own pages: name, the number phones dial, the participants' PIN and the moderator PIN
  (never shown; typing one replaces it, "No PIN" removes it), and whether participants wait
  for a moderator. A room is also a destination for numbers, IVR options and the call-flow
  editor. A saved room's page also shows who is in it now (`QPBX.Web.Tenant.ConferenceNow`),
  kept current from `ConferenceEvent`.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Events}
  alias QPBX.Core.Conference
  alias QPBX.Events.ConferenceEvent
  alias QPBX.Web.Tenant.ConferenceNow

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Events.subscribe(ConferenceEvent)

    {:ok,
     assign(socket,
       rooms: Core.list_conferences(socket.assigns.current_scope),
       saved_id: nil
     )}
  end

  @impl true
  def handle_info({:event, %ConferenceEvent{conference_id: id}}, socket) do
    if match?(%{room: %{id: ^id}}, socket.assigns),
      do: send_update(ConferenceNow, id: "room-now", refresh: true)

    {:noreply, socket}
  end

  def handle_info({:flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, apply_action(socket, socket.assigns.live_action, params)}

  defp apply_action(socket, :index, _),
    do: assign(socket, page_title: gettext("Conference rooms"), room: nil)

  defp apply_action(socket, :new, _),
    do:
      editing(
        socket,
        %Conference{tenant_id: socket.assigns.current_scope.tenant_id},
        gettext("New conference room")
      )

  defp apply_action(socket, :edit, %{"id" => id}) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        room = Core.get_conference!(socket.assigns.current_scope, id)
        editing(socket, room, room.name)

      :error ->
        push_navigate(socket, to: ~p"/app/conferences")
    end
  end

  defp editing(socket, room, title),
    do: assign(socket, page_title: title, room: room, form: to_form(Core.change_conference(room)))

  @impl true
  def handle_event("validate", %{"conference" => params}, socket) do
    cs = socket.assigns.room |> Core.change_conference(params) |> Map.put(:action, :validate)
    {:noreply, assign(socket, form: to_form(cs))}
  end

  def handle_event("save", %{"conference" => params}, socket) do
    %{current_scope: scope, current_account: actor, room: room} = socket.assigns

    result =
      if room.id,
        do: Core.update_conference(scope, room, params, actor),
        else: Core.create_conference(scope, params, actor)

    case result do
      {:ok, saved} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("%{name} saved.", name: saved.name))
         |> assign(rooms: Core.list_conferences(scope), saved_id: saved.id)
         |> push_patch(to: ~p"/app/conferences")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate)))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    room = Core.get_conference!(scope, id)
    {:ok, _} = Core.delete_conference(scope, room, actor)

    {:noreply,
     socket
     |> put_flash(:info, gettext("%{name} removed.", name: room.name))
     |> assign(rooms: Core.list_conferences(scope))
     |> push_patch(to: ~p"/app/conferences")}
  end

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Conference rooms")}
        <:subtitle>{gettext("Rooms where several callers talk together.")}</:subtitle>
        <:actions>
          <.link patch={~p"/app/conferences/new"} class="btn btn-primary" id="new-conference">
            <.icon name="hero-plus" class="size-4" /> {gettext("New conference room")}
          </.link>
        </:actions>
      </.header>
      <.live_component
        module={PagedTable}
        id="conferences"
        rows={@rooms}
        search={&"#{&1.name} #{&1.number}"}
        placeholder={gettext("Search conference rooms")}
        empty={gettext("No conference rooms yet.")}
        focus={@saved_id}
        row_click={&JS.patch(~p"/app/conferences/#{&1.id}")}
      >
        <:col :let={r} label={gettext("Conference room")}>
          <div class="flex items-center gap-3">
            <span class="h-9 min-w-9 px-2 shrink-0 rounded-[8px] bg-accent-pale text-secondary grid place-items-center text-sm font-semibold tabular-nums">
              {r.number || "—"}
            </span>
            <span class="font-semibold">{r.name}</span>
          </div>
        </:col>
        <:col :let={r} label={gettext("PINs")}>
          <.chip :if={r.pin_hash} tone={:plain}>{gettext("Participants")}</.chip>
          <.chip :if={r.moderator_pin_hash} tone={:plain}>{gettext("Moderator")}</.chip>
          <span :if={!r.pin_hash and !r.moderator_pin_hash} class="text-muted">
            {gettext("None")}
          </span>
        </:col>
        <:col :let={r} label={gettext("Starts")}>
          {if r.wait_for_moderator,
            do: gettext("When a moderator joins"),
            else: gettext("When the first caller joins")}
        </:col>
        <:action :let={r}>
          <.link
            phx-click="delete"
            phx-value-id={r.id}
            id={"delete-#{r.id}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Remove %{name}?", name: r.name)}
          >
            <.icon name="hero-trash" class="size-4" /> {gettext("Remove")}
          </.link>
        </:action>
      </.live_component>
    </Layouts.app>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@page_title}
        <:actions>
          <.link patch={~p"/app/conferences"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext(
              "All conference rooms"
            )}
          </.link>
        </:actions>
      </.header>

      <.form for={@form} id="conference-form" phx-change="validate" phx-submit="save">
        <div class="divide-y divide-base-300">
          <.section title={gettext("Conference room")} icon="hero-chat-bubble-left-right">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input field={@form[:name]} label={gettext("Name")} required />
              <.input
                field={@form[:number]}
                label={gettext("Number phones dial (optional)")}
                inputmode="numeric"
                dir="ltr"
              />
            </div>
          </.section>
          <.section
            title={gettext("PINs")}
            icon="hero-key"
            hint={
              gettext(
                "4 to 10 digits. Callers type a PIN and #. The moderator PIN joins as moderator; with only a moderator PIN, participants just press #."
              )
            }
          >
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.pin_field
                form={@form}
                field={:pin}
                remove={:remove_pin}
                saved={@room.pin_hash != nil}
                label={gettext("Participants' PIN")}
              />
              <.pin_field
                form={@form}
                field={:moderator_pin}
                remove={:remove_moderator_pin}
                saved={@room.moderator_pin_hash != nil}
                label={gettext("Moderator PIN")}
              />
            </div>
            <.input
              field={@form[:wait_for_moderator]}
              type="checkbox"
              label={gettext("Participants wait until a moderator joins")}
            />
          </.section>
        </div>
        <.form_actions>
          <.button variant="primary" id="save-conference">{gettext("Save")}</.button>
        </.form_actions>
      </.form>
      <.live_component
        :if={@room.id}
        module={ConferenceNow}
        id="room-now"
        room={@room}
        scope={@current_scope}
        account={@current_account}
      />
    </Layouts.app>
    """
  end

  attr :form, :any, required: true
  attr :field, :atom, required: true
  attr :remove, :atom, required: true
  attr :saved, :boolean, required: true
  attr :label, :string, required: true

  # A PIN is never shown: empty keeps the saved one; "No PIN" removes it.
  defp pin_field(assigns) do
    ~H"""
    <div>
      <.input
        field={@form[@field]}
        type="password"
        value=""
        inputmode="numeric"
        autocomplete="off"
        dir="ltr"
        label={
          if @saved, do: gettext("%{label} (saved; type to replace)", label: @label), else: @label
        }
      />
      <.input :if={@saved} field={@form[@remove]} type="checkbox" label={gettext("No PIN")} />
    </div>
    """
  end
end
