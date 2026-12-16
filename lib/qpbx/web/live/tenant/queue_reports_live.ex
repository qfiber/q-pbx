defmodule QPBX.Web.Tenant.QueueReportsLive do
  @moduledoc """
  Tenant admin: the queues' and agents' figures over a range of days (`/app/queues/reports`,
  `QPBX.Telephony.queue_report/2`): totals, calls by day and by hour of the day, a row per queue
  and per agent, both as CSV (`QPBX.Web.QueueReportsController`).
  """
  use QPBX.Web, :live_view
  import QPBX.Web.Dashboard, only: [stat: 1]
  import QPBX.Web.ReportParts, only: [csv: 1, n: 1, percent: 2, seconds: 1]
  alias QPBX.Telephony
  alias QPBX.Web.ReportParts
  alias QPBX.Web.Tenant.AgentStatus

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: gettext("Queue reports"),
       queues: QPBX.Core.list_queues(socket.assigns.current_scope)
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case Telephony.queue_report(socket.assigns.current_scope, params) do
      {:ok, report} ->
        filters = ReportParts.filters(report, params, ["queue_id"])
        {:noreply, assign(socket, r: report, filters: filters, form: to_form(filters, as: :f))}

      {:error, _} ->
        {:noreply,
         socket
         |> put_flash(:error, ReportParts.bad_range())
         |> push_patch(to: ~p"/app/queues/reports")}
    end
  end

  @impl true
  def handle_event("filter", %{"f" => f}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/app/queues/reports?#{f}")}

  defp series,
    do: [
      %{key: :answered, label: gettext("Answered"), color: 1},
      %{key: :abandoned, label: gettext("Hung up waiting"), color: 2},
      %{key: :overflow, label: gettext("Waited too long"), color: 3},
      %{key: :callback_requested, label: gettext("Asked for a call back"), color: 4}
    ]

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Queue reports")}
        <:subtitle>
          {gettext("A call counts on the day it joined the queue, in your organization's time zone.")}
        </:subtitle>
        <:actions>
          <.link patch={~p"/app/queues"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("All queues")}
          </.link>
        </:actions>
      </.header>

      <ReportParts.range
        form={@form}
        filters={@filters}
        path={&~p"/app/queues/reports?#{&1}"}
        timezone={@current_account.tenant.timezone}
      >
        <.input
          field={@form[:queue_id]}
          type="select"
          label={gettext("Queue")}
          prompt={gettext("All queues")}
          options={Enum.map(@queues, &{&1.name, &1.id})}
        />
      </ReportParts.range>

      <div class="grid grid-cols-2 lg:grid-cols-4 gap-3 sm:gap-4">
        <.stat
          id="stat-calls"
          icon="hero-queue-list"
          tone={:accent}
          label={gettext("Calls")}
          value={@r.total.calls}
        >
          {gettext("%{n} answered", n: @r.total.answered)}
        </.stat>
        <.stat
          id="stat-in-time"
          icon="hero-check-circle"
          tone={:ok}
          label={gettext("Answered in time")}
          value={percent(@r.total.in_time, @r.total.calls)}
        >
          {gettext("%{n} calls, within each queue's target", n: @r.total.in_time)}
        </.stat>
        <.stat
          id="stat-abandoned"
          icon="hero-phone-x-mark"
          tone={:warm}
          label={gettext("Hung up waiting")}
          value={@r.total.abandoned}
        >
          <span :if={@r.total.average_abandon_seconds}>
            {gettext("after %{time} on average", time: duration(@r.total.average_abandon_seconds))}
          </span>
        </.stat>
        <.stat
          id="stat-wait"
          icon="hero-clock"
          tone={:brand}
          label={gettext("Average wait for an answer")}
          value={seconds(@r.total.average_answer_seconds)}
        >
          {gettext("longest wait %{time}", time: duration(@r.total.longest_wait_seconds))}
        </.stat>
      </div>

      <ReportParts.charts days={@r.days} hours={@r.hours} series={series()} />

      <.section title={gettext("Queues")} icon="hero-queue-list">
        <.table id="report-queues" rows={@r.queues} row_id={&"queue-#{&1.id}"}>
          <:col :let={q} label={gettext("Queue")}>{q.name || gettext("Removed queue")}</:col>
          <:col :let={q} label={gettext("Calls")}><.n v={q.calls} /></:col>
          <:col :let={q} label={gettext("Answered")}><.n v={q.answered} /></:col>
          <:col :let={q} label={gettext("In time")}>
            <span :if={q.target_seconds}>
              <.n v={percent(q.in_time, q.calls)} />
              <span class="block text-xs text-muted">
                {gettext("within %{n} s", n: q.target_seconds)}
              </span>
            </span>
            <span :if={!q.target_seconds}>—</span>
          </:col>
          <:col :let={q} label={gettext("Hung up waiting")}>
            <.n v={q.abandoned} />
            <span :if={q.average_abandon_seconds} class="block text-xs text-muted">
              {gettext("after %{time}", time: duration(q.average_abandon_seconds))}
            </span>
          </:col>
          <:col :let={q} label={gettext("Waited too long")}><.n v={q.overflow} /></:col>
          <:col :let={q} label={gettext("Call backs")}>
            <.n v={q.callback_requested} />
            <span :if={q.callback_requested > 0} class="block text-xs text-muted">
              {gettext("%{answered} answered, %{failed} given up",
                answered: q.callback_answered,
                failed: q.callback_failed
              )}
            </span>
          </:col>
          <:col :let={q} label={gettext("Average wait")}>
            <.n v={seconds(q.average_answer_seconds)} />
            <span class="block text-xs text-muted">
              {gettext("longest wait %{time}", time: duration(q.longest_wait_seconds))}
            </span>
          </:col>
        </.table>
        <.csv id="queues-csv" href={export(@filters, "queues")} />
      </.section>

      <.section
        title={gettext("Agents")}
        icon="hero-users"
        hint={
          gettext(
            "Missed: the agent's phone rang for a queue call and was not answered. Pauses are for all of an agent's queues."
          )
        }
      >
        <.table id="report-agents" rows={@r.agents} row_id={&"agent-#{&1.id}"}>
          <:col :let={a} label={gettext("Agent")}>
            <span :if={a.number}>
              <span class="font-semibold tabular-nums">{a.number}</span> {a.name}
            </span>
            <span :if={!a.number}>{gettext("Removed extension")}</span>
          </:col>
          <:col :let={a} label={gettext("Calls taken")}><.n v={a.taken} /></:col>
          <:col :let={a} label={gettext("Talk time")}>
            <.n v={duration(a.talk_seconds)} />
            <span :if={a.taken > 0} class="block text-xs text-muted">
              {gettext("%{time} a call", time: duration(round(a.talk_seconds / a.taken)))}
            </span>
          </:col>
          <:col :let={a} label={gettext("Rest after calls")}>
            <.n v={duration(a.wrapup_seconds)} />
          </:col>
          <:col :let={a} label={gettext("Missed")}><.n v={a.missed} /></:col>
          <:col :let={a} label={gettext("Paused")}>
            <.n v={duration(a.paused_seconds)} />
            <span :for={p <- a.pauses} class="block text-xs text-muted">
              {AgentStatus.label("paused", p.reason)} · <.n v={duration(p.seconds)} /> ({p.count})
            </span>
          </:col>
        </.table>
        <.csv id="agents-csv" href={export(@filters, "agents")} />
      </.section>
    </Layouts.app>
    """
  end

  defp export(filters, part),
    do: ~p"/app/queues/reports/export?#{Map.put(filters, "part", part)}"
end
