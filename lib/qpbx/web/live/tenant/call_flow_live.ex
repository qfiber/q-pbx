defmodule QPBX.Web.Tenant.CallFlowLive do
  @moduledoc """
  Tenant admin: a phone number's call flow (`/app/numbers/:id/flow`), drawn as a tree
  (`QPBX.Web.CallFlow`): the number, then each time condition, IVR menu and ring group with
  their branches, down to extensions, voicemail, outside numbers or hang up. The palette lists
  where a call can go: drag an item onto a branch (hook `FlowDnD`), or click it and then the
  branch (phones, keyboard). A branch's × sends it nowhere; a box's pencil opens its form.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.CallFlow

  @refs ~w(did tc_open tc_closed ivr_key ivr_add ivr_timeout ivr_invalid rg_no_answer q_overflow an_next
          va_fallback)

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> {:ok, socket |> assign(did_id: id, picked: nil, query: "") |> load()}
      :error -> {:ok, push_navigate(socket, to: ~p"/app/numbers")}
    end
  end

  defp load(socket) do
    scope = socket.assigns.current_scope
    did = Core.get_did!(scope, socket.assigns.did_id)
    data = CallFlow.data(scope)

    assign(socket,
      page_title: gettext("Call flow"),
      did: did,
      data: data,
      tree: CallFlow.tree(did, data),
      rule: Core.number_rule(scope)
    )
  end

  @impl true
  def handle_event("search", %{"q" => q}, socket), do: {:noreply, assign(socket, query: q)}

  # Click a palette item (again to let go), then a branch.
  def handle_event("pick", %{"dest" => dest}, socket) do
    dest = decode_dest(dest)
    {:noreply, assign(socket, picked: if(socket.assigns.picked == dest, do: nil, else: dest))}
  end

  def handle_event("place", %{"slot" => slot}, %{assigns: %{picked: dest}} = socket)
      when not is_nil(dest),
      do: apply_change(socket, slot, dest)

  def handle_event("place", _params, socket),
    do:
      {:noreply,
       put_flash(socket, :info, gettext("Pick an item from the list first, or drag it here."))}

  # A drop from the palette (hook FlowDnD).
  def handle_event("assign", %{"slot" => slot, "dest" => dest}, socket),
    do: apply_change(socket, slot, decode_dest(dest))

  def handle_event("clear", %{"slot" => slot}, socket),
    do: apply_change(socket, slot, %{type: nil, id: nil})

  defp apply_change(socket, slot, dest) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    with {:ok, ref} <- decode_ref(slot),
         :ok <- CallFlow.assign(scope, ref, dest, actor) do
      {:noreply, socket |> assign(picked: nil) |> put_flash(:info, gettext("Saved.")) |> load()}
    else
      {:error, msg} -> {:noreply, put_flash(socket, :error, msg)}
    end
  end

  defp decode_ref(json) do
    case Jason.decode(json) do
      {:ok, [kind | rest]} when kind in @refs -> {:ok, List.to_tuple([kind | rest])}
      _ -> {:error, gettext("That branch is not known.")}
    end
  end

  defp decode_dest(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{"type" => t} = d}
      when t in ~w(extension voicemail ring_group queue time_condition ivr announcement
                voice_agent fax_box conference hangup) ->
        %{type: t, id: d["id"]}

      _ ->
        nil
    end
  end

  defp decode_dest(_), do: nil

  defp ref_json(ref), do: ref |> Tuple.to_list() |> Jason.encode!()
  defp dest_json(type, id), do: Jason.encode!(%{type: type, id: id})

  # The palette: every place a call can be sent, filtered by the search.
  defp palette(data, query) do
    q = String.downcase(query || "")

    data
    |> palette_groups()
    |> Enum.map(fn {title, icon, items} ->
      {title, icon,
       Enum.filter(items, fn {_, _, label} ->
         q == "" or String.contains?(String.downcase(label), q)
       end)}
    end)
    |> Enum.reject(fn {_, _, items} -> items == [] end)
  end

  defp palette_groups(data) do
    [
      {gettext("Extensions"), "hero-phone",
       for(
         e <- sorted(data.extensions, & &1.number),
         do: {"extension", e.id, CallFlow.ext_label(e)}
       )},
      {gettext("Voicemail"), "hero-inbox",
       for(
         e <- sorted(data.extensions, & &1.number),
         do: {"voicemail", e.id, gettext("Voicemail of %{ext}", ext: CallFlow.ext_label(e))}
       )},
      {gettext("Ring groups"), "hero-user-group", named(data.ring_groups, "ring_group")},
      {gettext("Time conditions"), "hero-clock", named(data.time_conditions, "time_condition")},
      {gettext("IVR menus"), "hero-squares-2x2", named(data.ivrs, "ivr")},
      {gettext("Announcements"), "hero-play-circle", named(data.announcements, "announcement")},
      {gettext("AI voice agents"), "hero-sparkles", named(data.voice_agents, "voice_agent")},
      {gettext("Fax boxes"), "hero-printer", named(data.fax_boxes, "fax_box")},
      {gettext("Queues"), "hero-queue-list", named(data.queues, "queue")},
      {gettext("Conference rooms"), "hero-chat-bubble-left-right",
       named(data.conferences, "conference")},
      {gettext("Other"), "hero-phone-x-mark", [{"hangup", nil, gettext("Hang up")}]}
    ]
  end

  defp sorted(map, by), do: map |> Map.values() |> Enum.sort_by(by)

  # Records picked by name: `{kind, id, name}` each, by name.
  defp named(map, kind), do: for(r <- sorted(map, & &1.name), do: {kind, r.id, r.name})

  defp edit_path(%{kind: "time_condition", id: id}), do: ~p"/app/time-conditions/#{id}"
  defp edit_path(%{kind: "ivr", id: id}), do: ~p"/app/ivrs/#{id}"
  defp edit_path(%{kind: "announcement", id: id}), do: ~p"/app/announcements/#{id}"
  defp edit_path(%{kind: "voice_agent", id: id}), do: ~p"/app/voice-agents/#{id}"
  defp edit_path(%{kind: "fax_box", id: id}), do: ~p"/app/fax-boxes/#{id}"
  defp edit_path(%{kind: "ring_group", id: id}), do: ~p"/app/ring-groups/#{id}"
  defp edit_path(%{kind: "queue", id: id}), do: ~p"/app/queues/#{id}"
  defp edit_path(%{kind: "conference", id: id}), do: ~p"/app/conferences/#{id}"

  defp edit_path(%{kind: k, id: id}) when k in ["extension", "voicemail"] and is_binary(id),
    do: ~p"/app/extensions/#{id}"

  defp edit_path(_), do: nil

  defp node_icon("did"), do: "hero-phone-arrow-down-left"
  defp node_icon("time_condition"), do: "hero-clock"
  defp node_icon("ivr"), do: "hero-squares-2x2"
  defp node_icon("announcement"), do: "hero-play-circle"
  defp node_icon("voice_agent"), do: "hero-sparkles"
  defp node_icon("fax_box"), do: "hero-printer"
  defp node_icon("ring_group"), do: "hero-user-group"
  defp node_icon("queue"), do: "hero-queue-list"
  defp node_icon("conference"), do: "hero-chat-bubble-left-right"
  defp node_icon("extension"), do: "hero-phone"
  defp node_icon("voicemail"), do: "hero-inbox"
  defp node_icon("external"), do: "hero-globe-alt"
  defp node_icon("hangup"), do: "hero-phone-x-mark"
  defp node_icon("loop"), do: "hero-arrow-uturn-up"
  defp node_icon(_), do: "hero-question-mark-circle"

  defp node_tone("time_condition"), do: :warm
  defp node_tone("ivr"), do: :brand
  defp node_tone("ring_group"), do: :ok
  defp node_tone("did"), do: :accent
  defp node_tone(_), do: :plain

  defp kind_label("time_condition"), do: gettext("Time condition")
  defp kind_label("ivr"), do: gettext("IVR menu")
  defp kind_label("announcement"), do: gettext("Announcement")
  defp kind_label("voice_agent"), do: gettext("AI voice agent")
  defp kind_label("fax_box"), do: gettext("Fax box")
  defp kind_label("ring_group"), do: gettext("Ring group")
  defp kind_label("queue"), do: gettext("Queue")
  defp kind_label("conference"), do: gettext("Conference room")
  defp kind_label("extension"), do: gettext("Extension")
  defp kind_label("voicemail"), do: gettext("Voicemail")
  defp kind_label("external"), do: gettext("Outside number")
  defp kind_label("hangup"), do: gettext("Hang up")
  defp kind_label("loop"), do: gettext("Back to")
  defp kind_label(_), do: ""

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Call flow")}
        <:subtitle>
          {gettext(
            "Where calls to this number go. Drag an item onto a branch, or click it and then the branch."
          )}
        </:subtitle>
        <:actions>
          <.link navigate={~p"/app/numbers"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("All numbers")}
          </.link>
        </:actions>
      </.header>

      <div id="call-flow" phx-hook="FlowDnD" class="grid lg:grid-cols-[16rem_1fr] gap-6 items-start">
        <aside
          class="rounded-[12px] border border-hairline bg-base-100 p-3 space-y-3 max-h-72 overflow-y-auto lg:max-h-[calc(100vh-6rem)] lg:sticky lg:top-20"
          id="flow-palette"
        >
          <form phx-change="search" id="palette-search">
            <input
              type="search"
              name="q"
              value={@query}
              placeholder={gettext("Search")}
              class="input input-sm w-full"
              phx-debounce="200"
            />
          </form>
          <div :for={{title, icon, items} <- palette(@data, @query)} class="space-y-1">
            <p class="text-xs font-semibold text-muted flex items-center gap-1">
              <.icon name={icon} class="size-3.5" /> {title}
            </p>
            <div class="flex flex-wrap gap-1.5 lg:block lg:space-y-1">
              <button
                :for={{type, id, label} <- items}
                type="button"
                draggable="true"
                data-dest={dest_json(type, id)}
                phx-click="pick"
                phx-value-dest={dest_json(type, id)}
                id={"item-#{type}-#{id || "x"}"}
                class={[
                  "lg:w-full text-start text-sm rounded-[8px] px-2 py-1.5 border cursor-grab hover:bg-base-200",
                  if(@picked == %{type: type, id: id},
                    do: "border-primary bg-base-200 font-semibold",
                    else: "border-hairline lg:border-transparent"
                  )
                ]}
              >
                {label}
              </button>
            </div>
          </div>
        </aside>

        <div class="overflow-x-auto" id="flow-tree">
          <.flow_node node={@tree} rule={@rule} picked={@picked} />
        </div>
      </div>
    </Layouts.app>
    """
  end

  attr :node, :map, required: true
  attr :rule, :any, required: true
  attr :picked, :map, default: nil

  defp flow_node(assigns) do
    ~H"""
    <div class="flow-node">
      <div class={[
        "inline-flex items-center gap-2 rounded-[10px] border border-hairline bg-base-100 shadow-card px-3 py-2",
        @node.kind == "loop" && "border-dashed"
      ]}>
        <span class={[
          "size-7 shrink-0 rounded-[7px] grid place-items-center",
          tone(node_tone(@node.kind))
        ]}>
          <.icon name={node_icon(@node.kind)} class="size-4" />
        </span>
        <span class="min-w-0">
          <span
            :if={kind_label(@node.kind) not in ["", @node.label]}
            class="block text-[11px] text-muted leading-tight"
          >
            {kind_label(@node.kind)}
          </span>
          <span class="font-medium text-sm" dir="auto">
            {if @node.kind == "did",
              do: QPBX.Core.Numbers.display(@node.label, @rule),
              else: @node.label}
          </span>
        </span>
        <.link
          :if={edit_path(@node)}
          navigate={edit_path(@node)}
          class="btn btn-ghost btn-xs"
          title={gettext("Edit")}
        >
          <.icon name="hero-pencil-square" class="size-4" />
          <span class="sr-only">{gettext("Edit")}</span>
        </.link>
      </div>
      <p :if={@node[:members]} class="text-xs text-muted mt-1 ms-2">
        {gettext("Rings: %{members}", members: Enum.join(Enum.reject(@node.members, &is_nil/1), ", "))}
      </p>

      <ul :if={@node.slots != []} class="flow-branches">
        <li :for={slot <- @node.slots} class="flow-branch">
          <div class="flex items-center gap-2 mb-1.5">
            <span class="text-xs font-semibold text-muted" dir="auto">{slot.label}</span>
            <button
              :if={slot.node}
              type="button"
              phx-click="clear"
              phx-value-slot={ref_json(slot.ref)}
              class="btn btn-ghost btn-xs px-1"
              title={gettext("Send nowhere")}
              data-confirm={gettext("Remove this branch?")}
            >
              <.icon name="hero-x-mark" class="size-3.5" />
              <span class="sr-only">{gettext("Send nowhere")}</span>
            </button>
          </div>
          <div
            data-slot={ref_json(slot.ref)}
            phx-click={(is_nil(slot.node) or @picked) && "place"}
            phx-value-slot={ref_json(slot.ref)}
            class={[
              "flow-drop rounded-[10px]",
              is_nil(slot.node) &&
                "w-fit border border-dashed border-hairline px-3 py-2 text-sm text-muted cursor-pointer hover:border-primary",
              @picked && "flow-drop-ready"
            ]}
            id={"slot-" <> Base.url_encode64(ref_json(slot.ref), padding: false)}
          >
            <span :if={is_nil(slot.node)}>
              {if elem(slot.ref, 0) == "ivr_add",
                do: gettext("Drop here to add a key"),
                else: gettext("Nowhere yet: drop or click to choose")}
            </span>
            <.flow_node :if={slot.node} node={slot.node} rule={@rule} picked={@picked} />
          </div>
        </li>
      </ul>
    </div>
    """
  end
end
