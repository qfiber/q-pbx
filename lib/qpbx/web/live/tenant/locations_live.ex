defmodule QPBX.Web.Tenant.LocationsLive do
  @moduledoc """
  Tenant admin: the company's locations, for emergency calls (#58). The list (`/app/locations`),
  a new location and one to edit on their own pages: a name, the civic address, coordinates, a
  call-back number (one of the company's), office networks, and whether it is the default.
  Under the list: the extension or ring group that rings on an emergency call (#59). Above it,
  the extensions and devices an emergency call would carry no location for (#60).
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.{Location, Numbers}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     assign(socket,
       locations: Core.list_locations(scope),
       unlocated: Core.unlocated(scope),
       numbers: Enum.map(Core.list_dids(scope), & &1.number),
       rule: Core.number_rule(scope),
       saved_id: nil,
       notify: notify_value(Core.emergency_notify(scope)),
       notify_choices: notify_choices(scope)
     )}
  end

  defp notify_value(%{type: nil}), do: ""
  defp notify_value(%{type: type, id: id}), do: "#{type}:#{id}"

  defp notify_choices(scope) do
    [
      {gettext("Extensions"),
       for(e <- Core.list_extensions(scope), do: {"#{e.number} #{e.name}", "extension:#{e.id}"})},
      {gettext("Ring groups"),
       for(g <- Core.list_ring_groups(scope), do: {"#{g.number} #{g.name}", "ring_group:#{g.id}"})}
    ]
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, apply_action(socket, socket.assigns.live_action, params)}

  defp apply_action(socket, :index, _),
    do: assign(socket, page_title: gettext("Locations"), location: nil)

  defp apply_action(socket, :new, _),
    do:
      editing(
        socket,
        %Location{tenant_id: socket.assigns.current_scope.tenant_id},
        gettext("New location")
      )

  defp apply_action(socket, :edit, %{"id" => id}) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        l = Core.get_location!(socket.assigns.current_scope, id)
        editing(socket, l, l.name)

      :error ->
        push_navigate(socket, to: ~p"/app/locations")
    end
  end

  defp editing(socket, l, title),
    do:
      assign(socket,
        page_title: title,
        location: l,
        networks_text: Enum.join(l.networks, ", "),
        form: to_form(Core.change_location(l))
      )

  @impl true
  def handle_event("validate", %{"location" => params}, socket) do
    cs =
      socket.assigns.location
      |> Core.change_location(clean(params))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(cs), networks_text: params["networks_text"])}
  end

  def handle_event("save", %{"location" => params}, socket) do
    %{current_scope: scope, current_account: actor, location: l} = socket.assigns

    result =
      if l.id,
        do: Core.update_location(scope, l, clean(params), actor),
        else: Core.create_location(scope, clean(params), actor)

    case result do
      {:ok, saved} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("%{name} saved.", name: saved.name))
         |> assign(locations: Core.list_locations(scope), saved_id: saved.id)
         |> assign(unlocated: Core.unlocated(scope))
         |> push_patch(to: ~p"/app/locations")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply,
         assign(socket,
           form: to_form(Map.put(cs, :action, :validate)),
           networks_text: params["networks_text"]
         )}
    end
  end

  def handle_event("set_notify", %{"notify" => value}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    {type, id} =
      case String.split(value, ":", parts: 2) do
        [type, id] -> {type, id}
        _ -> {nil, nil}
      end

    case Core.set_emergency_notify(
           scope,
           %{emergency_notify_type: type, emergency_notify_id: id},
           actor
         ) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Saved."))
         |> assign(notify: notify_value(Core.emergency_notify(scope)))}

      {:error, _} ->
        {:noreply,
         put_flash(socket, :error, gettext("That choice is not one of this organization's."))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    l = Core.get_location!(scope, id)
    {:ok, _} = Core.delete_location(scope, l, actor)

    {:noreply,
     socket
     |> put_flash(:info, gettext("%{name} removed.", name: l.name))
     |> assign(locations: Core.list_locations(scope), unlocated: Core.unlocated(scope))
     |> push_patch(to: ~p"/app/locations")}
  end

  defp clean(params),
    do:
      Map.put(
        params,
        "networks",
        String.split(params["networks_text"] || "", [",", " ", "\n"], trim: true)
      )

  defp address(l), do: Location.one_line(l)

  defp labels do
    [
      country: gettext("Country (two letters, e.g. IL)"),
      region: gettext("Region or state"),
      county: gettext("County"),
      city: gettext("City"),
      district: gettext("District or neighbourhood"),
      street: gettext("Street"),
      house_number: gettext("House number"),
      house_suffix: gettext("House number suffix"),
      floor: gettext("Floor"),
      room: gettext("Room"),
      postcode: gettext("Postcode"),
      extra: gettext("Other details (building, entrance)")
    ]
  end

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Locations")}
        <:subtitle>
          {gettext(
            "Where your phones are. An emergency call carries its phone's location: the office network it is on, else its own, else its extension's, else the default."
          )}
        </:subtitle>
        <:actions>
          <.link href={~p"/app/locations/numbers"} class="btn btn-sm" id="addresses-csv">
            <.icon name="hero-arrow-down-tray" class="size-4" /> {gettext("Numbers' addresses (CSV)")}
          </.link>
          <.link patch={~p"/app/locations/new"} class="btn btn-primary" id="new-location">
            <.icon name="hero-plus" class="size-4" /> {gettext("New location")}
          </.link>
        </:actions>
      </.header>
      <div
        :if={@unlocated != %{extensions: [], devices: [], numbers: []}}
        id="unlocated"
        role="alert"
        class="alert alert-warning items-start mb-4"
      >
        <.icon name="hero-exclamation-triangle" class="size-5 shrink-0" />
        <div class="space-y-1 text-sm">
          <p class="font-semibold">
            {gettext(
              "An emergency call from these would carry no location. Set a default location, or one for each."
            )}
          </p>
          <p :if={@unlocated.extensions != []} id="unlocated-extensions">
            {gettext("Extensions:")}
            <.link
              :for={e <- @unlocated.extensions}
              navigate={~p"/app/extensions/#{e.id}"}
              class="link me-2"
            >
              {e.number} {e.name}
            </.link>
          </p>
          <p :if={@unlocated.numbers != []} id="unlocated-numbers">
            {gettext("Numbers (a carrier keeping addresses by number has none for them):")}
            <span :for={n <- @unlocated.numbers} class="me-2" dir="ltr">{n}</span>
          </p>
          <p :if={@unlocated.devices != []} id="unlocated-devices">
            {gettext("Devices:")}
            <span :for={d <- @unlocated.devices} class="me-2">
              {d.extension}{if d.label != "", do: " (#{d.label})"}
            </span>
          </p>
        </div>
      </div>
      <.live_component
        module={PagedTable}
        id="locations"
        rows={@locations}
        search={&"#{&1.name} #{address(&1)} #{Enum.join(&1.networks, " ")}"}
        placeholder={gettext("Search by name, address or network")}
        empty={gettext("No locations yet.")}
        focus={@saved_id}
        row_click={&JS.patch(~p"/app/locations/#{&1.id}")}
      >
        <:col :let={l} label={gettext("Name")}>
          <span class="font-semibold">{l.name}</span>
          <.chip :if={l.is_default} tone={:brand} class="ms-1">{gettext("Default")}</.chip>
        </:col>
        <:col :let={l} label={gettext("Address")}>{address(l)}</:col>
        <:col :let={l} label={gettext("Office networks")}>
          <span dir="ltr">{Enum.join(l.networks, ", ")}</span>
        </:col>
        <:col :let={l} label={gettext("Call-back number")}>
          <span :if={l.callback_number} dir="ltr">{Numbers.display(l.callback_number, @rule)}</span>
        </:col>
        <:action :let={l}>
          <.link
            phx-click="delete"
            phx-value-id={l.id}
            id={"delete-#{l.id}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Remove %{name}?", name: l.name)}
          >
            <.icon name="hero-trash" class="size-4" /> {gettext("Remove")}
          </.link>
        </:action>
      </.live_component>

      <.section
        title={gettext("When a phone calls an emergency number")}
        icon="hero-bell-alert"
        class="mt-6"
      >
        <p class="text-sm text-base-content/70 mb-3">
          {gettext(
            "The company's admins are alerted (portal, email, push, alert webhooks: category Emergency calls). The extension or ring group chosen here also rings, showing who is calling and from where; whoever answers hears the call."
          )}
        </p>
        <form id="notify-form" phx-change="set_notify">
          <.input
            type="select"
            name="notify"
            id="notify"
            value={@notify}
            label={gettext("Also ring")}
            prompt={gettext("Nobody")}
            options={@notify_choices}
          />
        </form>
      </.section>
    </Layouts.app>
    """
  end

  def render(assigns) do
    assigns = assign(assigns, labels: labels())

    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@page_title}
        <:actions>
          <.link patch={~p"/app/locations"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" />
            {gettext("Locations")}
          </.link>
        </:actions>
      </.header>

      <.form for={@form} id="location-form" phx-change="validate" phx-submit="save">
        <div class="space-y-6">
          <.section title={gettext("Location")} icon="hero-map-pin">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input field={@form[:name]} label={gettext("Name")} required />
              <.input
                field={@form[:callback_number]}
                type="select"
                label={gettext("Call-back number")}
                prompt={gettext("None")}
                options={Enum.map(@numbers, &{Numbers.display(&1, @rule), &1})}
              />
            </div>
            <.input
              field={@form[:is_default]}
              type="checkbox"
              label={
                gettext("Default: devices and extensions with no location of their own are here")
              }
            />
          </.section>

          <.section
            title={gettext("Address")}
            icon="hero-home-modern"
            hint={gettext("As the emergency service should read it.")}
          >
            <div class="grid sm:grid-cols-2 lg:grid-cols-3 gap-x-4">
              <.input :for={{f, label} <- @labels} field={@form[f]} label={label} />
              <.input
                field={@form[:latitude]}
                type="number"
                step="any"
                label={gettext("Latitude")}
                dir="ltr"
              />
              <.input
                field={@form[:longitude]}
                type="number"
                step="any"
                label={gettext("Longitude")}
                dir="ltr"
              />
            </div>
          </.section>

          <.section
            title={gettext("Office networks")}
            icon="hero-globe-alt"
            hint={
              gettext(
                "A device that registers from one of these addresses is at this location for as long as it stays there."
              )
            }
          >
            <.input
              name="location[networks_text]"
              id="location_networks_text"
              value={@networks_text}
              label={gettext("Addresses and prefixes, separated by commas")}
              placeholder="203.0.113.10, 198.51.100.0/24"
              dir="ltr"
              errors={Enum.map(@form[:networks].errors, &translate_error/1)}
            />
          </.section>
        </div>
        <.form_actions>
          <.button variant="primary">{gettext("Save")}</.button>
        </.form_actions>
      </.form>
    </Layouts.app>
    """
  end
end
