defmodule QPBX.Web.Tenant.AgentStatus do
  @moduledoc """
  Queue agents with their status (available, paused with a reason, logged out), each changed in
  place. `show` is `{:queue, id}` (a queue's agents, for a tenant admin: `QueuesLive`) or
  `{:agent, extension_id}` (a user's own: `MyExtensionLive`; nothing when it is in no queue).
  The page follows `AgentStatusChanged` and refreshes it with `send_update/2`.
  """
  use QPBX.Web, :live_component
  alias QPBX.Core

  @impl true
  def update(assigns, socket), do: {:ok, socket |> assign(assigns) |> load()}

  defp load(socket) do
    agents =
      case {socket.assigns.show, Core.list_agents(socket.assigns.scope)} do
        {{:agent, id}, agents} ->
          Enum.filter(agents, &(&1.id == id))

        {{:queue, id}, agents} ->
          Enum.filter(agents, fn a -> Enum.any?(a.queues, &(&1.id == id)) end)
      end

    assign(socket, agents: agents)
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
    end

    {:noreply, load(socket)}
  end

  defp choices do
    [{gettext("Available"), "available"}, {gettext("Paused"), "paused"}] ++
      for(r <- Core.agent_pause_reasons(), do: {label("paused", r), "paused:#{r}"}) ++
      [{gettext("Logged out"), "logged_out"}]
  end

  defp value(%{status: status, reason: nil}), do: status
  defp value(%{status: status, reason: reason}), do: "#{status}:#{reason}"

  defp label("available", _), do: gettext("Available")
  defp label("logged_out", _), do: gettext("Logged out")
  defp label("paused", nil), do: gettext("Paused")
  defp label("paused", "break"), do: gettext("Paused: break")
  defp label("paused", "lunch"), do: gettext("Paused: lunch")
  defp label("paused", "meeting"), do: gettext("Paused: meeting")
  defp label("paused", "training"), do: gettext("Paused: training")
  defp label("paused", "other"), do: gettext("Paused: other")

  # Isolated left to right (U+2066, U+2069): Arabic text around it would reorder the date.
  defp ltr(text), do: "\u2066#{text}\u2069"

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}>
      <.section
        :if={@agents != []}
        title={if match?({:agent, _}, @show), do: gettext("My queues"), else: gettext("Agents now")}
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
            <span :if={match?({:queue, _}, @show)} class="font-semibold tabular-nums">
              {a.number}
            </span>
            <span :if={match?({:queue, _}, @show)}>{a.name}</span>
            <span :if={match?({:agent, _}, @show)}>{Enum.map_join(a.queues, ", ", & &1.name)}</span>
            <.chip tone={agent_tone(a.status)}>{label(a.status, a.reason)}</.chip>
            <span :if={a.since} class="text-sm text-muted">
              {gettext("since %{time}", time: ltr(local_time(a.since, @account.tenant.timezone)))}
            </span>
            <span class="grow"></span>
            <form id={"agent-form-#{a.id}"} phx-change="set" phx-target={@myself}>
              <input type="hidden" name="agent" value={a.id} />
              <select
                name="status"
                id={"agent-status-#{a.id}"}
                class="select select-sm"
                aria-label={gettext("Status of %{name}", name: a.name)}
              >
                {Phoenix.HTML.Form.options_for_select(choices(), value(a))}
              </select>
            </form>
          </li>
        </ul>
      </.section>
    </div>
    """
  end
end
