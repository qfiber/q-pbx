defmodule QPBX.Web.Tenant.RingGroupsLive do
  @moduledoc """
  Tenant admin: ring groups. The list (`/app/ring-groups`), a new one and one to edit on their
  own pages: name, the number phones dial, how it rings, for how long, the members in order
  (extensions or outside numbers), and where the call goes when nobody answers.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.RingGroup
  alias QPBX.Web.{DestinationFields, NumberInput}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     assign(socket,
       extensions: Core.list_extensions(scope),
       groups: Core.list_ring_groups(scope),
       time_conditions: Core.list_time_conditions(scope),
       ivrs: Core.list_ivrs(scope),
       fax_boxes: Core.list_fax_boxes(scope),
       saved_id: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, apply_action(socket, socket.assigns.live_action, params)}

  defp apply_action(socket, :index, _),
    do: assign(socket, page_title: gettext("Ring groups"), group: nil)

  defp apply_action(socket, :new, _),
    do:
      editing(
        socket,
        %RingGroup{tenant_id: socket.assigns.current_scope.tenant_id},
        gettext("New ring group")
      )

  defp apply_action(socket, :edit, %{"id" => id}) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        g = Core.get_ring_group!(socket.assigns.current_scope, id)
        editing(socket, g, g.name)

      :error ->
        push_navigate(socket, to: ~p"/app/ring-groups")
    end
  end

  defp editing(socket, group, title),
    do:
      assign(socket,
        page_title: title,
        group: group,
        form: to_form(Core.change_ring_group(group))
      )

  @impl true
  def handle_event("validate", %{"ring_group" => params}, socket) do
    cs =
      socket.assigns.group
      |> Core.change_ring_group(clean(params, socket))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(cs))}
  end

  def handle_event("save", %{"ring_group" => params}, socket) do
    %{current_scope: scope, current_account: actor, group: g} = socket.assigns
    params = clean(params, socket)

    result =
      if g.id,
        do: Core.update_ring_group(scope, g, params, actor),
        else: Core.create_ring_group(scope, params, actor)

    case result do
      {:ok, saved} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("%{name} saved.", name: saved.name))
         |> assign(groups: Core.list_ring_groups(scope), saved_id: saved.id)
         |> push_patch(to: ~p"/app/ring-groups")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate)))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    g = Core.get_ring_group!(scope, id)
    {:ok, _} = Core.delete_ring_group(scope, g, actor)

    {:noreply,
     socket
     |> put_flash(:info, gettext("%{name} removed.", name: g.name))
     |> assign(groups: Core.list_ring_groups(scope))
     |> push_patch(to: ~p"/app/ring-groups")}
  end

  # Outside numbers may be typed the local way; an empty "nobody answers" is nowhere.
  defp clean(params, socket) do
    scope = socket.assigns.current_scope

    members =
      Map.new(params["members"] || %{}, fn {k, m} ->
        {k, NumberInput.normalize(m, scope, ["number"])}
      end)

    params
    |> Map.put("members", members)
    |> NumberInput.normalize(scope, ["no_answer_number"])
  end

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      locale={@locale}
      current_account={@current_account}
      unread={assigns[:unread]}
      idle_timeout={@idle_timeout}
    >
      <.header>
        {gettext("Ring groups")}
        <:subtitle>{gettext("Several phones or numbers rung for one call.")}</:subtitle>
        <:actions>
          <.link patch={~p"/app/ring-groups/new"} class="btn btn-primary" id="new-ring-group">
            <.icon name="hero-plus" class="size-4" /> {gettext("New ring group")}
          </.link>
        </:actions>
      </.header>
      <.live_component
        module={PagedTable}
        id="ring-groups"
        rows={@groups}
        search={&"#{&1.name} #{&1.number}"}
        placeholder={gettext("Search ring groups")}
        empty={gettext("No ring groups yet.")}
        focus={@saved_id}
        row_click={&JS.patch(~p"/app/ring-groups/#{&1.id}")}
      >
        <:col :let={g} label={gettext("Ring group")}>
          <div class="flex items-center gap-3">
            <span class="h-9 min-w-9 px-2 shrink-0 rounded-[8px] bg-accent-pale text-secondary grid place-items-center text-sm font-semibold tabular-nums">
              {g.number || "—"}
            </span>
            <span class="font-semibold">{g.name}</span>
          </div>
        </:col>
        <:col :let={g} label={gettext("Rings")}>
          <.chip tone={:plain}>{strategy_label(g.strategy)}</.chip>
        </:col>
        <:col :let={g} label={gettext("Members")}>
          {ngettext("1 member", "%{count} members", length(g.members))}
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
    <Layouts.app
      flash={@flash}
      locale={@locale}
      current_account={@current_account}
      unread={assigns[:unread]}
      idle_timeout={@idle_timeout}
    >
      <.header>
        {@page_title}
        <:actions>
          <.link patch={~p"/app/ring-groups"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("All ring groups")}
          </.link>
        </:actions>
      </.header>

      <.form for={@form} id="ring-group-form" phx-change="validate" phx-submit="save">
        <div class="divide-y divide-base-300">
          <.section title={gettext("Ring group")} icon="hero-user-group">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input field={@form[:name]} label={gettext("Name")} required />
              <.input
                field={@form[:number]}
                label={gettext("Number phones dial (optional)")}
                inputmode="numeric"
                dir="ltr"
              />
              <.input
                field={@form[:strategy]}
                type="select"
                label={gettext("How it rings")}
                options={Enum.map(RingGroup.strategies(), &{strategy_label(&1), &1})}
              />
              <.input
                field={@form[:ring_seconds]}
                type="number"
                min="5"
                max="300"
                label={gettext("Ring for (seconds; each member, unless all at once)")}
              />
              <.input
                field={@form[:caller_hears]}
                type="select"
                label={gettext("Callers hear while it rings")}
                options={[
                  {gettext("Ringing"), "ringing"},
                  {gettext("The hold music (chosen on the Prompts page)"), "music"}
                ]}
              />
            </div>
          </.section>

          <.section
            title={gettext("Members")}
            icon="hero-users"
            hint={gettext("Rung in this order. An outside number goes out through your routes.")}
          >
            <p
              :for={msg <- Enum.map(@form[:members].errors, &translate_error/1)}
              class="text-error text-sm"
            >
              {msg}
            </p>
            <.inputs_for :let={m} field={@form[:members]}>
              <input type="hidden" name="ring_group[members_sort][]" value={m.index} />
              <div class="grid sm:grid-cols-[1fr_2fr_8rem_auto] gap-x-4 items-end">
                <.input
                  field={m[:type]}
                  type="select"
                  label={gettext("Member")}
                  prompt={gettext("Choose")}
                  options={[
                    {gettext("An extension"), "extension"},
                    {gettext("An outside number"), "external"}
                  ]}
                />
                <.input
                  :if={Phoenix.HTML.Form.input_value(m, :type) != "external"}
                  field={m[:extension_id]}
                  type="select"
                  label={gettext("Extension")}
                  prompt={gettext("Choose")}
                  options={Enum.map(@extensions, &{"#{&1.number} #{&1.name}", &1.id})}
                />
                <.input
                  :if={Phoenix.HTML.Form.input_value(m, :type) == "external"}
                  field={m[:number]}
                  label={gettext("Outside number")}
                  dir="ltr"
                />
                <.input
                  field={m[:ring_seconds]}
                  type="number"
                  min="5"
                  max="300"
                  label={gettext("Seconds")}
                  placeholder={to_string(@form[:ring_seconds].value)}
                />
                <label class="label cursor-pointer gap-2 mb-2">
                  <input
                    type="checkbox"
                    name="ring_group[members_drop][]"
                    value={m.index}
                    class="checkbox checkbox-sm"
                  />
                  {gettext("Remove")}
                </label>
              </div>
            </.inputs_for>
            <input type="hidden" name="ring_group[members_drop][]" />
            <button
              type="button"
              name="ring_group[members_sort][]"
              value="new"
              phx-click={JS.dispatch("change")}
              class="btn btn-sm"
              id="add-member"
            >
              <.icon name="hero-plus" class="size-4" /> {gettext("Add a member")}
            </button>
          </.section>

          <.section title={gettext("When nobody answers")} icon="hero-arrow-uturn-right">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <DestinationFields.fields
                form={@form}
                prefix="no_answer"
                label={gettext("The call goes to")}
                nowhere={gettext("Nowhere (the call ends)")}
                extensions={@extensions}
                ring_groups={Enum.reject(@groups, &(&1.id == @group.id))}
                time_conditions={@time_conditions}
                ivrs={@ivrs}
                fax_boxes={@fax_boxes}
              />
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

  defp strategy_label("all"), do: gettext("All at once")
  defp strategy_label("sequential"), do: gettext("One after another")
  defp strategy_label("round_robin"), do: gettext("Taking turns")
  defp strategy_label(other), do: other
end
