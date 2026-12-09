defmodule QPBX.Web.Tenant.PagingGroupsLive do
  @moduledoc """
  Tenant admin: paging groups. The list (`/app/paging-groups`), a new one and one to edit on
  their own pages: name, the number phones dial, and the extensions whose desk phones speak.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.PagingGroup

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     assign(socket,
       groups: Core.list_paging_groups(scope),
       extensions: Core.list_extensions(scope),
       codes: Core.feature_codes(scope),
       saved_id: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, apply_action(socket, socket.assigns.live_action, params)}

  defp apply_action(socket, :index, _),
    do: assign(socket, page_title: gettext("Paging groups"), group: nil)

  defp apply_action(socket, :new, _) do
    group = %PagingGroup{tenant_id: socket.assigns.current_scope.tenant_id}
    editing(socket, group, gettext("New paging group"))
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        g = Core.get_paging_group!(socket.assigns.current_scope, id)
        editing(socket, g, g.name)

      :error ->
        push_navigate(socket, to: ~p"/app/paging-groups")
    end
  end

  defp editing(socket, group, title),
    do:
      assign(socket,
        page_title: title,
        group: group,
        form: to_form(Core.change_paging_group(group))
      )

  @impl true
  def handle_event("validate", %{"paging_group" => params}, socket) do
    cs = Core.change_paging_group(socket.assigns.group, clean(params))
    {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate)))}
  end

  def handle_event("save", %{"paging_group" => params}, socket) do
    %{current_scope: scope, current_account: actor, group: g} = socket.assigns

    result =
      if g.id,
        do: Core.update_paging_group(scope, g, clean(params), actor),
        else: Core.create_paging_group(scope, clean(params), actor)

    case result do
      {:ok, saved} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("%{name} saved.", name: saved.name))
         |> assign(groups: Core.list_paging_groups(scope), saved_id: saved.id)
         |> push_patch(to: ~p"/app/paging-groups")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate)))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    g = Core.get_paging_group!(scope, id)
    {:ok, _} = Core.delete_paging_group(scope, g, actor)

    {:noreply,
     socket
     |> put_flash(:info, gettext("%{name} removed.", name: g.name))
     |> assign(groups: Core.list_paging_groups(scope))}
  end

  # The hidden empty choice (no box ticked) is no extension.
  defp clean(params),
    do: Map.update(params, "extension_ids", [], fn ids -> Enum.reject(ids, &(&1 == "")) end)

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Paging groups")}
        <:subtitle>
          {gettext(
            "Dial a group's number and speak: its desk phones answer by themselves and play your voice. For one extension, dial %{page} and its number; to talk both ways, %{intercom} and its number.",
            page: @codes["page"],
            intercom: @codes["intercom"]
          )}
        </:subtitle>
        <:actions>
          <.link patch={~p"/app/paging-groups/new"} class="btn btn-primary" id="new-paging-group">
            <.icon name="hero-plus" class="size-4" /> {gettext("New paging group")}
          </.link>
        </:actions>
      </.header>
      <.live_component
        module={PagedTable}
        id="paging-groups"
        rows={@groups}
        search={&"#{&1.name} #{&1.number}"}
        placeholder={gettext("Search paging groups")}
        empty={gettext("No paging groups yet.")}
        focus={@saved_id}
        row_click={&JS.patch(~p"/app/paging-groups/#{&1.id}")}
      >
        <:col :let={g} label={gettext("Paging group")}>
          <div class="flex items-center gap-3">
            <span class="h-9 min-w-9 px-2 shrink-0 rounded-[8px] bg-accent-pale text-secondary grid place-items-center text-sm font-semibold tabular-nums">
              {g.number}
            </span>
            <span class="font-semibold">{g.name}</span>
          </div>
        </:col>
        <:col :let={g} label={gettext("Extensions")}>
          {Enum.count(@extensions, &(&1.id in g.extension_ids))}
        </:col>
        <:action :let={g}>
          <.link
            phx-click="delete"
            phx-value-id={g.id}
            id={"delete-#{g.id}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Remove %{name}?", name: g.name)}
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
          <.link patch={~p"/app/paging-groups"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext(
              "All paging groups"
            )}
          </.link>
        </:actions>
      </.header>

      <.form for={@form} id="paging-group-form" phx-change="validate" phx-submit="save">
        <div class="divide-y divide-base-300">
          <.section title={gettext("Paging group")} icon="hero-megaphone">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input field={@form[:name]} label={gettext("Name")} required />
              <.input
                field={@form[:number]}
                label={gettext("Number phones dial")}
                inputmode="numeric"
                dir="ltr"
                required
              />
            </div>
          </.section>

          <.section
            title={gettext("Extensions")}
            icon="hero-users"
            hint={
              gettext(
                "Only their desk phones speak. A phone on a call or on do not disturb is left out."
              )
            }
          >
            <p
              :for={msg <- Enum.map(@form[:extension_ids].errors, &translate_error/1)}
              class="text-error text-sm"
            >
              {msg}
            </p>
            <input type="hidden" name="paging_group[extension_ids][]" value="" />
            <div class="grid sm:grid-cols-2 lg:grid-cols-3 gap-x-4 gap-y-2 max-h-96 overflow-y-auto">
              <label :for={e <- @extensions} class="label cursor-pointer justify-start gap-2">
                <input
                  type="checkbox"
                  name="paging_group[extension_ids][]"
                  value={e.id}
                  checked={e.id in (@form[:extension_ids].value || [])}
                  class="checkbox checkbox-sm"
                />
                <span class="text-base-content">
                  <span class="font-semibold tabular-nums">{e.number}</span> {e.name}
                </span>
              </label>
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
