defmodule QPBX.Web.Tenant.QueueLive do
  @moduledoc """
  Tenant admin: one queue now (`/app/queues/:id/live`, the wallboard): callers waiting, the
  longest wait, callers waiting to be called back, agents by state, each caller and each agent, whose status can be changed here
  (`AgentStatus`). Read again every second, the same as `GET /v1/queues/:id/live`.
  """
  use QPBX.Web, :live_view
  import QPBX.Web.Dashboard, only: [stat: 1]
  alias QPBX.Telephony

  @every 1_000

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    queue = QPBX.Core.get_queue!(socket.assigns.current_scope, id)
    if connected?(socket), do: :timer.send_interval(@every, :tick)
    {:ok, socket |> assign(page_title: queue.name, queue: queue) |> load()}
  end

  defp load(socket),
    do:
      assign(socket,
        live: Telephony.queue_live(socket.assigns.current_scope, socket.assigns.queue.id),
        now: DateTime.utc_now()
      )

  @impl true
  def handle_info(:tick, socket) do
    {:noreply, load(socket)}
  rescue
    # Deleted while open.
    Ecto.NoResultsError -> {:noreply, push_navigate(socket, to: ~p"/app/queues")}
  end

  defp count(live, states), do: Enum.count(live.agents, &(&1.state in states))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@queue.name}
        <:subtitle>{gettext("The queue now, updated every second.")}</:subtitle>
        <:actions>
          <.link navigate={~p"/app/queues/#{@queue.id}"} class="btn btn-sm">
            <.icon name="hero-cog-6-tooth" class="size-4" /> {gettext("Settings")}
          </.link>
          <.link navigate={~p"/app/queues"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("All queues")}
          </.link>
        </:actions>
      </.header>

      <div class="grid grid-cols-2 lg:grid-cols-4 gap-3 sm:gap-4">
        <.stat
          id="stat-waiting"
          icon="hero-queue-list"
          tone={:accent}
          label={gettext("Callers waiting")}
          value={@live.waiting}
          alert={@live.waiting > 0 and count(@live, ~w(available ringing on_call wrapup)) == 0}
        />
        <.stat
          id="stat-longest"
          icon="hero-clock"
          tone={:warm}
          label={gettext("Longest wait")}
          value={duration(@live.longest_wait_seconds)}
        />
        <.stat
          id="stat-available"
          icon="hero-user-plus"
          tone={:ok}
          label={gettext("Agents available")}
          value={count(@live, ~w(available))}
        >
          {gettext("of %{n}", n: length(@live.agents))}
        </.stat>
        <.stat
          id="stat-on-call"
          icon="hero-phone"
          tone={:brand}
          label={gettext("Agents on a call")}
          value={count(@live, ~w(on_call))}
        >
          {gettext("%{n} paused or logged out", n: count(@live, ~w(paused logged_out)))}
        </.stat>
      </div>

      <.section title={gettext("Waiting")} icon="hero-queue-list">
        <p :if={@live.callers == []} id="no-callers" class="text-sm text-muted">
          {gettext("Nobody is waiting.")}
        </p>
        <ol id="callers" class="divide-y divide-base-300">
          <li
            :for={{c, n} <- Enum.with_index(@live.callers, 1)}
            id={"caller-#{c.call_id}"}
            class="py-2 flex flex-wrap items-center gap-x-3 gap-y-1"
          >
            <span class="text-muted tabular-nums">{n}</span>
            <span class="font-semibold" dir="ltr">{c.caller || "—"}</span>
            <.chip :if={c.ringing} tone={:accent}>{gettext("Ringing an agent")}</.chip>
            <span class="grow"></span>
            <span class="tabular-nums" dir="ltr">
              {duration(max(DateTime.diff(@now, c.since), 0))}
            </span>
          </li>
        </ol>
      </.section>

      <.section
        :if={@queue.callback_enabled or @live.callbacks != []}
        title={gettext("To be called back")}
        icon="hero-phone-arrow-up-right"
        hint={gettext("They hung up and keep their place in the queue.")}
      >
        <p :if={@live.callbacks == []} id="no-callbacks" class="text-sm text-muted">
          {gettext("Nobody is waiting to be called back.")}
        </p>
        <ol id="callbacks" class="divide-y divide-base-300">
          <li
            :for={c <- @live.callbacks}
            id={"callback-#{c.id}"}
            class="py-2 flex flex-wrap items-center gap-x-3 gap-y-1"
          >
            <span class="font-semibold" dir="ltr">{c.number}</span>
            <.chip :if={c.calling} tone={:accent}>{gettext("Being called")}</.chip>
            <.chip :if={!c.calling and c.tried > 0} tone={:plain}>
              {gettext("Not answered %{n} of %{of} times, again at %{time}",
                n: c.tried,
                of: @queue.callback_tries,
                time: local_time(c.next_at, @current_account.tenant.timezone, "%H:%M")
              )}
            </.chip>
            <span class="grow"></span>
            <span class="tabular-nums" dir="ltr">
              {duration(max(DateTime.diff(@now, c.since), 0))}
            </span>
          </li>
        </ol>
      </.section>

      <.live_component
        module={QPBX.Web.Tenant.AgentStatus}
        id="agents"
        scope={@current_scope}
        account={@current_account}
        agents={@live.agents}
      />
    </Layouts.app>
    """
  end
end
