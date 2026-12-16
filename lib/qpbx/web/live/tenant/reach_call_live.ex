defmodule QPBX.Web.Tenant.ReachCallLive do
  @moduledoc """
  Tenant admin: one Reach call (`/app/reach/calls/:id`, #45), live: each try and how it ended, the
  keys pressed menu by menu, and the call record once answered.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Reach}
  alias QPBX.Events.ReachCallChanged
  alias QPBX.Web.ReachParts

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket), do: QPBX.Events.subscribe(ReachCallChanged)
    scope = socket.assigns.current_scope

    case Reach.get(scope, id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, gettext("No calls found."))
         |> push_navigate(to: ~p"/app/reach")}

      call ->
        {:ok,
         assign(socket,
           page_title: gettext("Reach"),
           call: call,
           timezone: Core.my_tenant(scope).timezone,
           menu: scope |> Core.list_ivrs() |> Enum.find(&(&1.id == call.ivr_id))
         )}
    end
  end

  @impl true
  def handle_info({:event, %ReachCallChanged{reach_call_id: id}}, socket) do
    %{call: call, current_scope: scope} = socket.assigns
    changed = id == call.id && Reach.get(scope, id)
    {:noreply, if(changed, do: assign(socket, call: changed), else: socket)}
  end

  def handle_info(_, socket), do: {:noreply, socket}

  # `{n, at, outcome}`; the try going on has no outcome yet.
  defp tries(call) do
    call.tried_at
    |> Enum.with_index()
    |> Enum.map(fn {at, i} -> {i + 1, at, Enum.at(call.tried_outcomes, i)} end)
  end

  defp at(nil, _tz), do: "—"
  defp at(time, tz), do: local_time(time, tz, "%Y-%m-%d %H:%M:%S")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        <ReachParts.number call={@call} />
        <:subtitle><span id="reach-state"><ReachParts.state call={@call} /></span></:subtitle>
        <:actions>
          <.link navigate={~p"/app/reach"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("Reach")}
          </.link>
          <.link
            :if={@call.call_id && @call.status == "done"}
            navigate={~p"/app/calls/#{@call.call_id}"}
            class="btn btn-sm"
            id="call-record"
          >
            <.icon name="hero-clock" class="size-4" /> {gettext("Call record")}
          </.link>
        </:actions>
      </.header>

      <.list>
        <:item
          :if={@call.reason not in [nil, @call.outcome] and is_nil(@call.answered_at)}
          title={gettext("Reason")}
        >
          <span dir="auto">{ReachParts.reason(@call.reason) || @call.reason}</span>
        </:item>
        <:item title={gettext("IVR menu")}>{if @menu, do: @menu.name, else: "—"}</:item>
        <:item title={gettext("Number shown")}>
          <span dir="ltr">{@call.from_number || "—"}</span>
        </:item>
        <:item title={gettext("Your reference")}>
          <span class="break-all" dir="ltr">{@call.external_id || "—"}</span>
        </:item>
        <:item title={gettext("Asked for")}>
          <span dir="ltr">{at(@call.inserted_at, @timezone)}</span>
        </:item>
        <:item :if={@call.due_at} title={gettext("Placed from")}>
          <span dir="ltr">{at(@call.due_at, @timezone)}</span>
        </:item>
        <:item title={gettext("Answered")}>
          <span dir="ltr">{at(@call.answered_at, @timezone)}</span>
        </:item>
        <:item title={gettext("Ended")}>
          <span dir="ltr">{at(@call.ended_at, @timezone)}</span>
        </:item>
      </.list>

      <.section title={gettext("Tries")} icon="hero-arrow-path">
        <p :if={@call.tried_at == []} class="text-sm text-muted">{gettext("Not tried yet.")}</p>
        <.table :if={@call.tried_at != []} id="reach-tries" rows={tries(@call)}>
          <:col :let={{n, _, _}} label="#">{n}</:col>
          <:col :let={{_, at, _}} label={gettext("When")}>
            <span class="tabular-nums" dir="ltr">{at(at, @timezone)}</span>
          </:col>
          <:col :let={{_, _, outcome}} label={gettext("Result")}>
            {if outcome, do: ReachParts.outcome_label(outcome), else: "—"}
          </:col>
        </.table>
      </.section>

      <.section title={gettext("Keys pressed")} icon="hero-hashtag">
        <p :if={@call.keys == []} class="text-sm text-muted">{gettext("None.")}</p>
        <.table :if={@call.keys != []} id="reach-keys" rows={@call.keys}>
          <:col :let={k} label={gettext("IVR menu")}>{k["menu"]}</:col>
          <:col :let={k} label={gettext("Key")}>
            <span class="font-semibold" dir="ltr">{k["key"]}</span>
            <.chip :if={!k["valid"]} tone={:warm}>{gettext("Not in the menu")}</.chip>
          </:col>
        </.table>
      </.section>
    </Layouts.app>
    """
  end
end
