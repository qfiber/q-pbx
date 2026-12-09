defmodule QPBX.Web.Tenant.CallReportsLive do
  @moduledoc """
  Tenant admin: the company's calls with the outside over a range of days (`/app/calls/reports`,
  `QPBX.Telephony.call_report/2`): totals, calls by day and by hour of the day, a row per number,
  ring group and extension, each as CSV (`QPBX.Web.CallReportsController`).
  """
  use QPBX.Web, :live_view
  import QPBX.Web.Dashboard, only: [stat: 1]
  import QPBX.Web.ReportParts, only: [csv: 1, n: 1, percent: 2, seconds: 1]
  alias QPBX.{Core, Telephony}
  alias QPBX.Core.Numbers
  alias QPBX.Web.{PagedTable, ReportParts}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    rule = Core.number_rule(scope)

    {:ok,
     assign(socket,
       page_title: gettext("Call reports"),
       rule: rule,
       numbers: Enum.map(Core.list_dids(scope), &{Numbers.display(&1.number, rule), &1.number})
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case Telephony.call_report(socket.assigns.current_scope, params) do
      {:ok, report} ->
        filters = ReportParts.filters(report, params, ["number", "extension"])
        {:noreply, assign(socket, r: report, filters: filters, form: to_form(filters, as: :f))}

      {:error, _} ->
        {:noreply,
         socket
         |> put_flash(:error, ReportParts.bad_range())
         |> push_patch(to: ~p"/app/calls/reports")}
    end
  end

  @impl true
  def handle_event("filter", %{"f" => f}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/app/calls/reports?#{f}")}

  defp series,
    do: [
      %{key: :answered, label: gettext("Came in, answered"), color: 1},
      %{key: :missed, label: gettext("Came in, missed"), color: 2},
      %{key: :outgoing, label: gettext("Went out"), color: 3}
    ]

  defp export(filters, part),
    do: ~p"/app/calls/reports/export?#{Map.put(filters, "part", part)}"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Call reports")}
        <:subtitle>
          {gettext(
            "Calls with the outside, in your organization's time zone. Calls between your extensions are not counted."
          )}
        </:subtitle>
        <:actions>
          <.link navigate={~p"/app/calls"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("All calls")}
          </.link>
        </:actions>
      </.header>

      <ReportParts.range
        form={@form}
        filters={@filters}
        path={&~p"/app/calls/reports?#{&1}"}
        timezone={@current_account.tenant.timezone}
      >
        <.input
          field={@form[:number]}
          type="select"
          label={gettext("Came in on")}
          prompt={gettext("All numbers")}
          options={@numbers}
        />
        <.input
          field={@form[:extension]}
          label={gettext("Extension")}
          placeholder={gettext("All")}
          inputmode="numeric"
          phx-debounce="400"
          dir="ltr"
        />
      </ReportParts.range>

      <div class="grid grid-cols-2 lg:grid-cols-4 gap-3 sm:gap-4">
        <.stat
          id="stat-incoming"
          icon="hero-phone-arrow-down-left"
          tone={:accent}
          label={gettext("Came in")}
          value={@r.total.incoming}
        >
          {gettext("%{n} answered", n: @r.total.answered)}
        </.stat>
        <.stat
          id="stat-missed"
          icon="hero-phone-x-mark"
          tone={:warm}
          label={gettext("Missed")}
          value={@r.total.missed}
        >
          {gettext("%{percent} of the calls that came in",
            percent: percent(@r.total.missed, @r.total.incoming)
          )}
        </.stat>
        <.stat
          id="stat-outgoing"
          icon="hero-phone-arrow-up-right"
          tone={:brand}
          label={gettext("Went out")}
          value={@r.total.outgoing}
        >
          {gettext("%{n} answered", n: @r.total.outgoing_answered)}
        </.stat>
        <.stat
          id="stat-talk"
          icon="hero-clock"
          tone={:ok}
          label={gettext("Talk time")}
          value={duration(@r.total.talk_seconds)}
        >
          {gettext("%{time} a call", time: seconds(@r.total.average_talk_seconds))}
        </.stat>
      </div>

      <ReportParts.charts days={@r.days} hours={@r.hours} series={series()} />
      <.csv id="days-csv" href={export(@filters, "days")} />

      <.section
        title={gettext("Numbers")}
        icon="hero-hashtag"
        hint={
          gettext(
            "Answered: a person took the call. A call that ended in a menu, a queue or voicemail is missed."
          )
        }
      >
        <.live_component
          module={PagedTable}
          id="report-numbers"
          rows={@r.numbers}
          row_id={&"number-#{&1.number}"}
          empty={gettext("No calls in these days.")}
        >
          <:col :let={r} label={gettext("Number")}>
            <span class="font-semibold tabular-nums" dir="ltr">
              {Numbers.display(r.number, @rule)}
            </span>
          </:col>
          <:col :let={r} label={gettext("Calls")}><.n v={r.calls} /></:col>
          <:col :let={r} label={gettext("Answered")}><.share n={r.answered} of={r.calls} /></:col>
          <:col :let={r} label={gettext("Missed")}><.n v={r.missed} /></:col>
          <:col :let={r} label={gettext("Talk time")}><.n v={duration(r.talk_seconds)} /></:col>
        </.live_component>
        <.csv :if={@r.numbers != []} id="numbers-csv" href={export(@filters, "numbers")} />
      </.section>

      <.section
        title={gettext("Ring groups")}
        icon="hero-user-group"
        hint={gettext("Missed: nobody in the group took the call, wherever it went next.")}
      >
        <.live_component
          module={PagedTable}
          id="report-ring-groups"
          rows={@r.ring_groups}
          row_id={&"group-#{&1.id}"}
          empty={gettext("No calls in these days.")}
        >
          <:col :let={g} label={gettext("Ring group")}>{g.name}</:col>
          <:col :let={g} label={gettext("Calls")}><.n v={g.calls} /></:col>
          <:col :let={g} label={gettext("Answered")}><.share n={g.answered} of={g.calls} /></:col>
          <:col :let={g} label={gettext("Missed")}><.n v={g.missed} /></:col>
        </.live_component>
        <.csv :if={@r.ring_groups != []} id="groups-csv" href={export(@filters, "ring_groups")} />
      </.section>

      <.section
        title={gettext("Extensions")}
        icon="hero-users"
        hint={
          gettext(
            "Missed: the phone rang and was not answered, and no other phone took the call first."
          )
        }
      >
        <.live_component
          module={PagedTable}
          id="report-extensions"
          rows={@r.extensions}
          row_id={&"extension-#{&1.number}"}
          search={&"#{&1.number} #{&1.name}"}
          placeholder={gettext("Number or name")}
          empty={gettext("No calls in these days.")}
        >
          <:col :let={e} label={gettext("Extension")}>
            <span class="font-semibold tabular-nums">{e.number}</span>
            {e.name || gettext("Removed extension")}
          </:col>
          <:col :let={e} label={gettext("Answered")}><.n v={e.answered} /></:col>
          <:col :let={e} label={gettext("Missed")}><.n v={e.missed} /></:col>
          <:col :let={e} label={gettext("Went out")}><.n v={e.placed} /></:col>
          <:col :let={e} label={gettext("Talk time")}><.n v={duration(e.talk_seconds)} /></:col>
        </.live_component>
        <.csv :if={@r.extensions != []} id="extensions-csv" href={export(@filters, "extensions")} />
      </.section>
    </Layouts.app>
    """
  end

  attr :n, :integer, required: true
  attr :of, :integer, required: true

  defp share(assigns) do
    ~H"""
    <.n v={@n} /> <span class="text-xs text-muted"><.n v={percent(@n, @of)} /></span>
    """
  end
end
