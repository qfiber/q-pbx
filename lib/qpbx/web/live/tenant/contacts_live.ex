defmodule QPBX.Web.Tenant.ContactsLive do
  @moduledoc """
  Tenant admin: the company phonebook (#50). The list with search (`/app/contacts`), import and
  export as CSV, a new contact and one to edit on their own pages: name, company, up to five
  numbers typed the local way (the first is the main number) and a speed dial.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.{Contact, Numbers}
  alias QPBX.Web.NumberInput

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     assign(socket,
       contacts: Core.list_contacts(scope),
       rule: Core.number_rule(scope),
       saved_id: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, apply_action(socket, socket.assigns.live_action, params)}

  defp apply_action(socket, :index, _),
    do: assign(socket, page_title: gettext("Phonebook"), contact: nil)

  defp apply_action(socket, :new, _),
    do:
      editing(
        socket,
        %Contact{tenant_id: socket.assigns.current_scope.tenant_id},
        gettext("New contact")
      )

  defp apply_action(socket, :edit, %{"id" => id}) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        c = Core.get_contact!(socket.assigns.current_scope, id)
        editing(socket, c, c.name)

      :error ->
        push_navigate(socket, to: ~p"/app/contacts")
    end
  end

  defp editing(socket, c, title),
    do:
      assign(socket,
        page_title: title,
        contact: c,
        numbers_text: shown(c.numbers, socket.assigns.rule),
        form: to_form(Core.change_contact(c))
      )

  @impl true
  def handle_event("validate", %{"contact" => params}, socket) do
    cs =
      socket.assigns.contact
      |> Core.change_contact(clean(params, socket))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(cs), numbers_text: params["numbers_text"])}
  end

  def handle_event("save", %{"contact" => params}, socket) do
    %{current_scope: scope, current_account: actor, contact: c} = socket.assigns
    attrs = clean(params, socket)

    result =
      if c.id,
        do: Core.update_contact(scope, c, attrs, actor),
        else: Core.create_contact(scope, attrs, actor)

    case result do
      {:ok, saved} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("%{name} saved.", name: saved.name))
         |> assign(contacts: Core.list_contacts(scope), saved_id: saved.id)
         |> push_patch(to: ~p"/app/contacts")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply,
         assign(socket,
           form: to_form(Map.put(cs, :action, :validate)),
           numbers_text: params["numbers_text"]
         )}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    c = Core.get_contact!(scope, id)
    {:ok, _} = Core.delete_contact(scope, c, actor)

    {:noreply,
     socket
     |> put_flash(:info, gettext("%{name} removed.", name: c.name))
     |> assign(contacts: Core.list_contacts(scope))
     |> push_patch(to: ~p"/app/contacts")}
  end

  defp clean(params, socket) do
    params
    |> Map.put("numbers", NumberInput.split(params["numbers_text"]))
    |> NumberInput.normalize(socket.assigns.current_scope, ["numbers"])
  end

  defp shown(numbers, rule), do: Enum.map_join(numbers, ", ", &Numbers.display(&1, rule))

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Phonebook")}
        <:subtitle>
          {gettext("Callers from these numbers are shown by name; desk phones list them too.")}
        </:subtitle>
        <:actions>
          <.link href={~p"/app/contacts/export"} class="btn btn-ghost btn-sm" id="export-contacts">
            <.icon name="hero-arrow-down-tray" class="size-4" /> {gettext("Export")}
          </.link>
          <.link navigate={~p"/app/contacts/import"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-up-tray" class="size-4" /> {gettext("Import")}
          </.link>
          <.link patch={~p"/app/contacts/new"} class="btn btn-primary" id="new-contact">
            <.icon name="hero-plus" class="size-4" /> {gettext("New contact")}
          </.link>
        </:actions>
      </.header>
      <.live_component
        module={PagedTable}
        id="contacts"
        rows={@contacts}
        search={&"#{&1.name} #{&1.company} #{shown(&1.numbers, @rule)} #{Enum.join(&1.numbers, " ")}"}
        placeholder={gettext("Search by name, company or number")}
        empty={gettext("No contacts yet.")}
        focus={@saved_id}
        row_click={&JS.patch(~p"/app/contacts/#{&1.id}")}
      >
        <:col :let={c} label={gettext("Name")}>
          <span class="font-semibold">{c.name}</span>
          <span :if={c.company} class="block text-xs text-muted">{c.company}</span>
        </:col>
        <:col :let={c} label={gettext("Numbers")}>
          <span dir="ltr">{shown(c.numbers, @rule)}</span>
        </:col>
        <:col :let={c} label={gettext("Speed dial")}>{c.speed_dial}</:col>
        <:action :let={c}>
          <.link
            phx-click="delete"
            phx-value-id={c.id}
            id={"delete-#{c.id}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Remove %{name}?", name: c.name)}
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
          <.link patch={~p"/app/contacts"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" />
            {gettext("Phonebook")}
          </.link>
        </:actions>
      </.header>

      <.form for={@form} id="contact-form" phx-change="validate" phx-submit="save">
        <.section title={gettext("Contact")} icon="hero-identification">
          <div class="grid sm:grid-cols-2 gap-x-4">
            <.input field={@form[:name]} label={gettext("Name")} required />
            <.input field={@form[:company]} label={gettext("Company")} />
            <div>
              <.input
                name="contact[numbers_text]"
                id="contact_numbers_text"
                value={@numbers_text}
                label={gettext("Numbers")}
                placeholder="07700 900123, 020 7946 0123"
                dir="ltr"
                errors={Enum.map(@form[:numbers].errors, &translate_error/1)}
              />
              <p class="text-xs text-muted -mt-1 mb-2">
                {gettext("Up to five, separated by commas. The first is the main number.")}
              </p>
            </div>
            <div>
              <.input field={@form[:speed_dial]} label={gettext("Speed dial")} dir="ltr" />
              <p class="text-xs text-muted -mt-1 mb-2">
                {gettext("A short number any extension dials to call the main number.")}
              </p>
            </div>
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
