defmodule QPBX.Web.Tenant.AgentStatus do
  @moduledoc """
  Queue agents with their status (available, paused with a reason, logged out), each changed in
  place. Either `agents` (a queue's, with their live `state`, for a tenant admin: `QueueLive`,
  which gets `:tick` after a change) or `own`, an extension id (a user's own status:
  `MyExtensionLive`, which refreshes it with `send_update/2` on `AgentStatusChanged`; nothing
  when it is in no queue).
  """
  use QPBX.Web, :live_component
  alias QPBX.Core

  @impl true
  def update(assigns, socket),
    do:
      {:ok,
       socket
       |> assign_new(:own, fn -> nil end)
       |> assign(assigns)
       |> assign_new(:reasons, fn %{scope: scope} -> Core.call_settings(scope).pause_reasons end)
       |> load()}

  defp load(%{assigns: %{own: nil}} = socket), do: socket

  defp load(%{assigns: %{own: id, scope: scope}} = socket),
    do: assign(socket, agents: List.wrap(Core.get_agent(scope, id)))

  # A queue's agent on a call (#51): the admin's own phone rings to listen.
  def handle_event("listen", %{"number" => n} = params, socket) do
    %{scope: scope, account: me, agents: agents} = socket.assigns

    socket =
      if Enum.any?(agents, &(&1.number == n)),
        do: QPBX.Web.LiveCallsParts.listen(socket, scope, me, params),
        else: socket

    {:noreply, socket}
  end

  # Only an agent shown here: a user changes their own status, never another's.
  @impl true
  def handle_event("set", %{"agent" => id, "status" => value}, socket) do
    if Enum.any?(socket.assigns.agents, &(&1.id == id)) do
      {status, reason} =
        case String.split(value, ":", parts: 2) do
          [status, reason] -> {status, reason}
          [status] -> {status, nil}
        end

      %{scope: scope, account: actor} = socket.assigns
      # A value not offered is refused by Core; the page shows what is saved.
      Core.set_agent_status(scope, id, %{status: status, reason: reason}, actor)
      if !socket.assigns.own, do: send(self(), :tick)
    end

    {:noreply, load(socket)}
  end

  # The agent's reason now stays a choice when the company's list no longer has it.
  defp choices(reasons, now) do
    [{gettext("Available"), "available"}, {gettext("Paused"), "paused"}] ++
      for(r <- Enum.uniq(reasons ++ List.wrap(now)), do: {label("paused", r), "paused:#{r}"}) ++
      [{gettext("Logged out"), "logged_out"}]
  end

  defp value(%{status: status, reason: nil}), do: status
  defp value(%{status: status, reason: reason}), do: "#{status}:#{reason}"

  @doc "A status in words, a pause with its reason."
  def label("available", _), do: gettext("Available")
  def label("logged_out", _), do: gettext("Logged out")
  def label("paused", nil), do: gettext("Paused")
  def label("paused", reason), do: gettext("Paused: %{reason}", reason: reason_name(reason))

  @doc "A pause reason in words: the ones every company starts with are keys, its own are as typed."
  def reason_name("break"), do: gettext("break")
  def reason_name("lunch"), do: gettext("lunch")
  def reason_name("meeting"), do: gettext("meeting")
  def reason_name("training"), do: gettext("training")
  def reason_name("other"), do: gettext("other")
  def reason_name(reason), do: reason

  # What the agent does now (a queue's live state), else its status.
  defp state_label("ringing", _), do: gettext("Ringing")
  defp state_label("on_call", _), do: gettext("On a call")
  defp state_label("wrapup", _), do: gettext("Resting after a call")
  defp state_label("dnd", _), do: gettext("Do not disturb")
  defp state_label("unreachable", _), do: gettext("Phone not reachable")
  defp state_label(status, reason), do: label(status, reason)

  # Isolated left to right (U+2066, U+2069): Arabic text around it would reorder the date.
  defp ltr(text), do: "\u2066#{text}\u2069"

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}>
      <.section
        :if={@agents != []}
        title={if @own, do: gettext("My queues"), else: gettext("Agents")}
        icon="hero-users"
        hint={
          gettext(
            "Calls are offered to available agents only. A status is for all of an agent's queues."
          )
        }
      >
        <ul class="divide-y divide-base-300">
          <li
            :for={a <- @agents}
            id={"agent-#{a.id}"}
            class="py-2 flex flex-wrap items-center gap-x-3 gap-y-2"
          >
            <span :if={!@own} class="font-semibold tabular-nums">
              {a.number}
            </span>
            <span :if={!@own}>{a.name}</span>
            <span :if={@own}>{Enum.map_join(a.queues, ", ", & &1.name)}</span>
            <.chip tone={agent_tone(a[:state] || a.status)}>
              {state_label(a[:state] || a.status, a.reason)}
            </.chip>
            <span :if={a.since && a[:state] in [nil, a.status]} class="text-sm text-muted">
              {gettext("since %{time}", time: ltr(local_time(a.since, @account.tenant.timezone)))}
            </span>
            <span class="grow"></span>
            <QPBX.Web.LiveCallsParts.listen_buttons
              :if={!@own and a[:state] == "on_call" and @account.extension_id}
              number={a.number}
              id={"agent-#{a.id}"}
              target={@myself}
            />
            <form id={"agent-form-#{a.id}"} phx-change="set" phx-target={@myself}>
              <input type="hidden" name="agent" value={a.id} />
              <select
                name="status"
                id={"agent-status-#{a.id}"}
                class="select select-sm"
                aria-label={gettext("Status of %{name}", name: a.name)}
              >
                {Phoenix.HTML.Form.options_for_select(choices(@reasons, a.reason), value(a))}
              </select>
            </form>
          </li>
        </ul>
      </.section>
    </div>
    """
  end
end
