defmodule QPBX.Web.Tenant.QueuesLive do
  @moduledoc """
  Tenant admin: call queues. The list (`/app/queues`), a new one and one to edit on their own
  pages: name, the number phones dial, which agent is offered a call first, how long each offer
  rings, the longest wait, the rest after a call, the agents, and where a caller goes after the
  longest wait, and whether callers may ask to be called back. Callers wait
  with the queue's own hold music, else the company's (chosen on the Prompts page).
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Telephony}
  alias QPBX.Core.Queue
  alias QPBX.Web.{DestinationFields, NumberInput}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(DestinationFields.choices(scope))
     |> assign(saved_id: nil, prompts: Telephony.list_prompts(scope))}
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, apply_action(socket, socket.assigns.live_action, params)}

  defp apply_action(socket, :index, _),
    do: assign(socket, page_title: gettext("Queues"), queue: nil)

  defp apply_action(socket, :new, _),
    do:
      editing(
        socket,
        %Queue{tenant_id: socket.assigns.current_scope.tenant_id},
        gettext("New queue")
      )

  defp apply_action(socket, :edit, %{"id" => id}) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        q = Core.get_queue!(socket.assigns.current_scope, id)
        editing(socket, q, q.name)

      :error ->
        push_navigate(socket, to: ~p"/app/queues")
    end
  end

  defp editing(socket, queue, title),
    do: assign(socket, page_title: title, queue: queue, form: to_form(Core.change_queue(queue)))

  @impl true
  def handle_event("validate", %{"queue" => params}, socket) do
    cs =
      socket.assigns.queue
      |> Core.change_queue(clean(params, socket))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(cs))}
  end

  def handle_event("save", %{"queue" => params}, socket) do
    %{current_scope: scope, current_account: actor, queue: q} = socket.assigns
    params = clean(params, socket)

    result =
      if q.id,
        do: Core.update_queue(scope, q, params, actor),
        else: Core.create_queue(scope, params, actor)

    case result do
      {:ok, saved} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("%{name} saved.", name: saved.name))
         |> assign(queues: Core.list_queues(scope), saved_id: saved.id)
         |> push_patch(to: ~p"/app/queues")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate)))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    q = Core.get_queue!(scope, id)
    {:ok, _} = Core.delete_queue(scope, q, actor)

    {:noreply,
     socket
     |> put_flash(:info, gettext("%{name} removed.", name: q.name))
     |> assign(queues: Core.list_queues(scope))
     |> push_patch(to: ~p"/app/queues")}
  end

  # An overflow number may be typed the local way; an empty longest wait is none.
  defp clean(params, socket) do
    params
    |> Map.update("max_wait_seconds", nil, &blank_to_nil/1)
    |> Map.update("announce_seconds", nil, &blank_to_nil/1)
    |> NumberInput.normalize(socket.assigns.current_scope, ["overflow_number"])
  end

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Queues")}
        <:subtitle>{gettext("Callers wait with music until an agent is free.")}</:subtitle>
        <:actions>
          <.link navigate={~p"/app/queues/reports"} class="btn" id="queue-reports">
            <.icon name="hero-chart-bar" class="size-4" /> {gettext("Reports")}
          </.link>
          <.link patch={~p"/app/queues/new"} class="btn btn-primary" id="new-queue">
            <.icon name="hero-plus" class="size-4" /> {gettext("New queue")}
          </.link>
        </:actions>
      </.header>
      <.live_component
        module={PagedTable}
        id="queues"
        rows={@queues}
        search={&"#{&1.name} #{&1.number}"}
        placeholder={gettext("Search queues")}
        empty={gettext("No queues yet.")}
        focus={@saved_id}
        row_click={&JS.patch(~p"/app/queues/#{&1.id}")}
      >
        <:col :let={q} label={gettext("Queue")}>
          <div class="flex items-center gap-3">
            <span class="h-9 min-w-9 px-2 shrink-0 rounded-[8px] bg-accent-pale text-secondary grid place-items-center text-sm font-semibold tabular-nums">
              {q.number || "—"}
            </span>
            <span class="font-semibold">{q.name}</span>
          </div>
        </:col>
        <:col :let={q} label={gettext("Offers calls to")}>
          <.chip tone={:plain}>{strategy_label(q.strategy)}</.chip>
        </:col>
        <:col :let={q} label={gettext("Agents")}>
          {ngettext("1 agent", "%{count} agents", length(q.members))}
        </:col>
        <:action :let={q}>
          <.link
            navigate={~p"/app/queues/#{q.id}/live"}
            id={"live-#{q.id}"}
            class="btn btn-ghost btn-xs"
          >
            <.icon name="hero-signal" class="size-4" /> {gettext("Live")}
          </.link>
          <.link
            phx-click="delete"
            phx-value-id={q.id}
            id={"delete-#{q.id}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Remove %{name}?", name: q.name)}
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
          <.link :if={@queue.id} navigate={~p"/app/queues/#{@queue.id}/live"} class="btn btn-sm">
            <.icon name="hero-signal" class="size-4" /> {gettext("Live")}
          </.link>
          <.link patch={~p"/app/queues"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("All queues")}
          </.link>
        </:actions>
      </.header>

      <.form for={@form} id="queue-form" phx-change="validate" phx-submit="save">
        <div class="divide-y divide-base-300">
          <.section
            title={gettext("Queue")}
            icon="hero-queue-list"
            hint={gettext("Callers wait with the hold music chosen on the Prompts page.")}
          >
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
                label={gettext("A call is offered to")}
                options={Enum.map(Queue.strategies(), &{strategy_label(&1), &1})}
              />
              <.input
                field={@form[:ring_seconds]}
                type="number"
                min="5"
                max="120"
                label={gettext("Each offer rings for (seconds)")}
              />
              <.input
                field={@form[:max_wait_seconds]}
                type="number"
                min="10"
                max="7200"
                label={gettext("Longest wait (seconds; empty: no limit)")}
              />
              <.input
                field={@form[:wrapup_seconds]}
                type="number"
                min="0"
                max="600"
                label={gettext("Rest after a call (seconds)")}
              />
              <.input
                field={@form[:target_seconds]}
                type="number"
                min="1"
                max="3600"
                label={gettext("Answered in time within (seconds), for the reports")}
              />
              <.input
                field={@form[:announce_seconds]}
                type="number"
                min="20"
                max="600"
                label={gettext("Say position and estimated wait every (seconds; empty: never)")}
              />
              <.input
                field={@form[:hold_prompt_id]}
                type="select"
                label={gettext("Callers wait with")}
                options={QPBX.Web.Tenant.PromptsLive.hold_choices(@prompts)}
              />
            </div>
          </.section>

          <.section
            title={gettext("Agents")}
            icon="hero-users"
            hint={
              gettext(
                "Offered calls when free: logged in, not paused, not on a call, not resting after one, not on do not disturb."
              )
            }
          >
            <p
              :for={msg <- Enum.map(@form[:members].errors, &translate_error/1)}
              class="text-error text-sm"
            >
              {msg}
            </p>
            <.inputs_for :let={m} field={@form[:members]}>
              <input type="hidden" name="queue[members_sort][]" value={m.index} />
              <div class="grid sm:grid-cols-[1fr_auto] gap-x-4 items-end">
                <.input
                  field={m[:extension_id]}
                  type="select"
                  label={gettext("Extension")}
                  prompt={gettext("Choose")}
                  options={Enum.map(@extensions, &{"#{&1.number} #{&1.name}", &1.id})}
                />
                <label class="label cursor-pointer gap-2 mb-2">
                  <input
                    type="checkbox"
                    name="queue[members_drop][]"
                    value={m.index}
                    class="checkbox checkbox-sm"
                  />
                  {gettext("Remove")}
                </label>
              </div>
            </.inputs_for>
            <input type="hidden" name="queue[members_drop][]" />
            <button
              type="button"
              name="queue[members_sort][]"
              value="new"
              phx-click={JS.dispatch("change")}
              class="btn btn-sm"
              id="add-agent"
            >
              <.icon name="hero-plus" class="size-4" /> {gettext("Add an agent")}
            </button>
          </.section>

          <.section
            title={gettext("Call back")}
            icon="hero-phone-arrow-up-right"
            hint={
              gettext(
                "A caller may press a key, hang up and be called back when it is their turn. The call back goes out through your outbound routes, uses your plan's minutes and follows your dial rules."
              )
            }
          >
            <.input
              field={@form[:callback_enabled]}
              type="checkbox"
              label={gettext("Callers may ask to be called back")}
            />
            <div
              :if={Ecto.Changeset.get_field(@form.source, :callback_enabled)}
              id="callback-settings"
              class="grid sm:grid-cols-2 gap-x-4"
            >
              <.input
                field={@form[:callback_after_seconds]}
                type="number"
                min="5"
                max="3600"
                label={gettext("Offered after waiting (seconds)")}
              />
              <.input
                field={@form[:callback_key]}
                type="select"
                label={gettext("The key to press")}
                options={Enum.map(0..9, &to_string/1)}
              />
              <.input
                field={@form[:callback_ring_seconds]}
                type="number"
                min="10"
                max="120"
                label={gettext("The call back rings for (seconds)")}
              />
              <.input
                field={@form[:callback_tries]}
                type="number"
                min="1"
                max="10"
                label={gettext("Tries, when nobody answers")}
              />
              <.input
                field={@form[:callback_retry_minutes]}
                type="number"
                min="1"
                max="1440"
                label={gettext("Minutes between tries")}
              />
              <.input
                field={@form[:callback_max_hours]}
                type="number"
                min="1"
                max="168"
                label={gettext("Given up after (hours)")}
              />
              <div class="sm:col-span-2">
                <.input
                  field={@form[:callback_other_number]}
                  type="checkbox"
                  label={gettext("The caller may type another number to be called on")}
                />
              </div>
            </div>
          </.section>

          <.section title={gettext("After the longest wait")} icon="hero-arrow-uturn-right">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <DestinationFields.fields
                form={@form}
                prefix="overflow"
                label={gettext("The call goes to")}
                nowhere={gettext("Nowhere (the call ends)")}
                extensions={@extensions}
                ring_groups={@ring_groups}
                time_conditions={@time_conditions}
                ivrs={@ivrs}
                fax_boxes={@fax_boxes}
                conferences={@conferences}
                announcements={@announcements}
                voice_agents={@voice_agents}
                queues={Enum.reject(@queues, &(&1.id == @queue.id))}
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

  defp strategy_label("longest_idle"), do: gettext("The agent free the longest")
  defp strategy_label("round_robin"), do: gettext("Each agent in turn")
  defp strategy_label("ring_all"), do: gettext("Every free agent at once")
  defp strategy_label("fewest_calls"), do: gettext("The agent with the fewest calls today")
  defp strategy_label(other), do: other
end
