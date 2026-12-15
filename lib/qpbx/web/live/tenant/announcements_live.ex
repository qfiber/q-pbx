defmodule QPBX.Web.Tenant.AnnouncementsLive do
  @moduledoc """
  Tenant admin: announcements (#48). The list (`/app/announcements`), a new one and one to edit
  on their own pages: the recording (one of the company's prompts), whether a key skips it, and
  where the call goes after it.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Telephony}
  alias QPBX.Core.Announcement
  alias QPBX.Web.{DestinationFields, NumberInput}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(DestinationFields.choices(scope))
     |> assign(prompts: Telephony.list_prompts(scope), saved_id: nil)}
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, apply_action(socket, socket.assigns.live_action, params)}

  defp apply_action(socket, :index, _),
    do: assign(socket, page_title: gettext("Announcements"), announcement: nil)

  defp apply_action(socket, :new, _),
    do:
      editing(
        socket,
        %Announcement{tenant_id: socket.assigns.current_scope.tenant_id},
        gettext("New announcement")
      )

  defp apply_action(socket, :edit, %{"id" => id}) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        a = Core.get_announcement!(socket.assigns.current_scope, id)
        editing(socket, a, a.name)

      :error ->
        push_navigate(socket, to: ~p"/app/announcements")
    end
  end

  defp editing(socket, a, title),
    do:
      assign(socket,
        page_title: title,
        announcement: a,
        form: to_form(Core.change_announcement(a))
      )

  @impl true
  def handle_event("validate", %{"announcement" => params}, socket) do
    cs =
      socket.assigns.announcement
      |> Core.change_announcement(clean(params, socket))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(cs))}
  end

  def handle_event("save", %{"announcement" => params}, socket) do
    %{current_scope: scope, current_account: actor, announcement: a} = socket.assigns
    params = clean(params, socket)

    result =
      if a.id,
        do: Core.update_announcement(scope, a, params, actor),
        else: Core.create_announcement(scope, params, actor)

    case result do
      {:ok, saved} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("%{name} saved.", name: saved.name))
         |> assign(announcements: Core.list_announcements(scope), saved_id: saved.id)
         |> push_patch(to: ~p"/app/announcements")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate)))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    a = Core.get_announcement!(scope, id)
    {:ok, _} = Core.delete_announcement(scope, a, actor)

    {:noreply,
     socket
     |> put_flash(:info, gettext("%{name} removed.", name: a.name))
     |> assign(announcements: Core.list_announcements(scope))
     |> push_patch(to: ~p"/app/announcements")}
  end

  defp clean(params, socket),
    do: NumberInput.normalize(params, socket.assigns.current_scope, ["next_number"])

  defp prompt_name(prompts, id),
    do: Enum.find_value(prompts, gettext("(removed)"), &(&1.id == id && &1.name))

  defp next_label(%{next_type: nil}), do: gettext("Hang up")

  defp next_label(%{next_type: type}),
    do: Enum.find_value(DestinationFields.kinds(), type, fn {label, t} -> t == type && label end)

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Announcements")}
        <:subtitle>{gettext("A recording played to the caller, then the call goes on.")}</:subtitle>
        <:actions>
          <.link patch={~p"/app/announcements/new"} class="btn btn-primary" id="new-announcement">
            <.icon name="hero-plus" class="size-4" /> {gettext("New announcement")}
          </.link>
        </:actions>
      </.header>
      <.live_component
        module={PagedTable}
        id="announcements"
        rows={@announcements}
        search={& &1.name}
        placeholder={gettext("Search announcements")}
        empty={gettext("No announcements yet.")}
        focus={@saved_id}
        row_click={&JS.patch(~p"/app/announcements/#{&1.id}")}
      >
        <:col :let={a} label={gettext("Announcement")}>
          <span class="font-semibold">{a.name}</span>
        </:col>
        <:col :let={a} label={gettext("Recording")}>{prompt_name(@prompts, a.prompt_id)}</:col>
        <:col :let={a} label={gettext("Then")}>{next_label(a)}</:col>
        <:action :let={a}>
          <.link
            phx-click="delete"
            phx-value-id={a.id}
            id={"delete-#{a.id}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Remove %{name}?", name: a.name)}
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
          <.link patch={~p"/app/announcements"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" />
            {gettext("All announcements")}
          </.link>
        </:actions>
      </.header>

      <.form for={@form} id="announcement-form" phx-change="validate" phx-submit="save">
        <div class="divide-y divide-base-300">
          <.section title={gettext("Announcement")} icon="hero-play-circle">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input field={@form[:name]} label={gettext("Name")} required />
              <.input
                :if={@prompts != []}
                field={@form[:prompt_id]}
                type="select"
                label={gettext("Recording")}
                prompt={gettext("Choose")}
                options={Enum.map(@prompts, &{&1.name, &1.id})}
              />
              <div :if={@prompts == []} class="fieldset mb-2">
                <span class="label mb-1">{gettext("Recording")}</span>
                <p class="text-sm text-base-content/70">
                  {gettext("No prompts yet.")}
                  <.link navigate={~p"/app/prompts"} class="link link-primary">
                    {gettext("Upload one")}
                  </.link>
                </p>
                <p
                  :for={msg <- Enum.map(@form[:prompt_id].errors, &translate_error/1)}
                  class="text-error text-sm"
                >
                  {msg}
                </p>
              </div>
              <.input
                field={@form[:skippable]}
                type="checkbox"
                label={gettext("Callers may skip it with any key")}
              />
            </div>
          </.section>

          <.section title={gettext("After it")} icon="hero-arrow-uturn-right">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <div>
                <DestinationFields.fields
                  form={@form}
                  prefix="next"
                  label={gettext("Then the call goes to")}
                  nowhere={gettext("Hang up")}
                  extensions={@extensions}
                  ring_groups={@ring_groups}
                  time_conditions={@time_conditions}
                  ivrs={@ivrs}
                  announcements={@announcements}
                  voice_agents={@voice_agents}
                  fax_boxes={@fax_boxes}
                  conferences={@conferences}
                  queues={@queues}
                />
              </div>
            </div>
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
