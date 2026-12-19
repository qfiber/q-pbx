defmodule QPBX.Web.Tenant.ReachLive do
  @moduledoc """
  Tenant admin: the company's Reach calls (`/app/reach`, #45), newest first, searched and paged,
  live as they go; a waiting one can be cancelled. "Test call" calls a number or an extension with
  a chosen menu, to hear it before any software asks for calls.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Reach}
  alias QPBX.Events.ReachCallChanged
  alias QPBX.Reach.Call
  alias QPBX.Web.{Dashboard, ReachParts}

  @page 50
  # A burst of calls is read again at most this often.
  @reload_ms 500

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: QPBX.Events.subscribe(ReachCallChanged)
    scope = socket.assigns.current_scope

    {:ok,
     assign(socket,
       page_title: gettext("Reach"),
       in_plan: Reach.plan?(scope.tenant_id),
       menus: scope |> Core.list_ivrs() |> Enum.map(&{&1.name, &1.id}),
       timezone: Core.my_tenant(scope).timezone,
       testing: false,
       test: test_form(%Call{} |> Ecto.Changeset.change()),
       reloading: false
     )}
  end

  defp test_form(cs), do: to_form(cs, as: :test)

  @impl true
  def handle_params(params, _uri, socket) do
    filters = Map.take(params, ~w(from to number external_id ivr_id status outcome))

    case Integer.parse(params["page"] || "1") do
      {page, ""} when page > 0 ->
        {:noreply, socket |> assign(filters: filters, page: page) |> load()}

      _ ->
        {:noreply, push_patch(socket, to: ~p"/app/reach")}
    end
  end

  defp load(socket) do
    %{current_scope: scope, filters: filters, page: page, timezone: tz} = socket.assigns
    rows = Reach.list(scope, filters, tz, limit: @page + 1, offset: (page - 1) * @page)

    assign(socket,
      form: to_form(filters, as: :f),
      calls: Enum.take(rows, @page),
      more: length(rows) > @page,
      summary: Reach.summary(scope, tz)
    )
  end

  @impl true
  def handle_info({:event, %ReachCallChanged{tenant_id: tid}}, socket) do
    if tid == socket.assigns.current_scope.tenant_id and not socket.assigns.reloading do
      Process.send_after(self(), :reload, @reload_ms)
      {:noreply, assign(socket, reloading: true)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(:reload, socket), do: {:noreply, socket |> assign(reloading: false) |> load()}
  def handle_info(_, socket), do: {:noreply, socket}

  @impl true
  def handle_event("filter", %{"f" => f}, socket) do
    f = f |> Enum.reject(fn {_k, v} -> v in ["", nil] end) |> Map.new()
    {:noreply, push_patch(socket, to: ~p"/app/reach?#{f}")}
  end

  def handle_event("compose", _, socket),
    do: {:noreply, assign(socket, testing: !socket.assigns.testing)}

  def handle_event("test", %{"test" => params}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    attrs = params |> Map.take(~w(number ivr_id)) |> Map.put("test", true)

    case QPBX.Telephony.reach_call(scope, attrs, actor) do
      {:ok, %{status: "done"} = call} ->
        why = ReachParts.reason(call.reason) || ReachParts.outcome_label(call.outcome)
        {:noreply, socket |> put_flash(:error, why) |> load()}

      {:ok, call} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Calling %{number}.", number: call.number))
         |> assign(testing: false)
         |> load()}

      {:error, :no_reach} ->
        {:noreply, put_flash(socket, :error, gettext("Your plan does not include this."))}

      {:error, cs} ->
        cs = %{cs | action: :validate, params: Map.merge(cs.params || %{}, params)}
        {:noreply, assign(socket, test: test_form(cs))}
    end
  end

  def handle_event("cancel_call", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    {kind, text} =
      case Reach.cancel(scope, id, actor) do
        {:ok, _} -> {:info, gettext("Cancelled.")}
        _ -> {:error, gettext("That call is not waiting any more.")}
      end

    {:noreply, socket |> put_flash(kind, text) |> load()}
  end

  defp menu_name(menus, id),
    do: Enum.find_value(menus, "—", fn {name, menu} -> menu == id && name end)

  defp shown(call, tz), do: local_time(call.inserted_at, tz, :seconds)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Reach")}
        <:subtitle>
          {gettext(
            "Calls your own software asks for through the API; whoever answers gets one of your IVR menus."
          )}
        </:subtitle>
        <:actions>
          <button
            :if={@in_plan}
            type="button"
            phx-click="compose"
            class="btn btn-primary btn-sm"
            id="test-call"
          >
            <.icon name="hero-phone-arrow-up-right" class="size-4" /> {gettext("Test call")}
          </button>
          <.link navigate={~p"/app/reach/settings"} class="btn btn-ghost btn-sm" id="reach-settings">
            <.icon name="hero-adjustments-horizontal" class="size-4" /> {gettext("Calling rules")}
          </.link>
          <.link navigate={~p"/app/reach/opt-outs"} class="btn btn-ghost btn-sm" id="reach-opt-outs">
            <.icon name="hero-no-symbol" class="size-4" /> {gettext("Do not call again")}
          </.link>
        </:actions>
      </.header>

      <p
        :if={!@in_plan}
        id="reach-not-in-plan"
        class="rounded-[10px] bg-warm-pale text-warm-ink p-3 text-sm mb-4"
      >
        {gettext("Your plan does not include Reach: ask your provider.")}
      </p>

      <.form :if={@testing} for={@test} id="test-form" phx-submit="test">
        <p class="text-sm text-muted mb-3">
          {gettext(
            "Calls at once, whatever the calling hours, and plays the menu as your customers hear it."
          )}
          <.link :if={@menus == []} navigate={~p"/app/ivrs/new"} class="link">
            {gettext("Create a menu first.")}
          </.link>
        </p>
        <div class="grid sm:grid-cols-[1fr_1fr_auto] gap-x-4 items-start">
          <.input
            field={@test[:number]}
            label={gettext("Extension, or the test number of your calling rules")}
            dir="ltr"
            required
          />
          <.input field={@test[:ivr_id]} type="select" label={gettext("IVR menu")} options={@menus} />
          <.button variant="primary" class="mt-6" disabled={@menus == []}>{gettext("Call")}</.button>
        </div>
      </.form>

      <div class="grid grid-cols-2 lg:grid-cols-4 gap-4" id="reach-summary">
        <Dashboard.stat
          id="reach-waiting"
          icon="hero-clock"
          label={gettext("Waiting")}
          value={@summary.waiting}
        />
        <Dashboard.stat
          id="reach-in-progress"
          icon="hero-signal"
          label={gettext("In progress")}
          value={@summary.in_progress}
        />
        <Dashboard.stat
          id="reach-today"
          icon="hero-calendar"
          label={gettext("Asked for today")}
          value={@summary.today}
        />
        <Dashboard.stat
          id="reach-answered-today"
          icon="hero-check-circle"
          tone={:ok}
          label={gettext("Answered, of today's")}
          value={@summary.answered_today}
        />
      </div>

      <.form for={@form} id="reach-filter" phx-change="filter" phx-submit="filter">
        <div class="grid sm:grid-cols-3 lg:grid-cols-4 gap-x-4">
          <.input field={@form[:from]} type="date" label={gettext("From")} />
          <.input field={@form[:to]} type="date" label={gettext("To")} />
          <.input
            field={@form[:number]}
            label={gettext("Number contains")}
            dir="ltr"
            phx-debounce="300"
          />
          <.input
            field={@form[:external_id]}
            label={gettext("Your reference")}
            dir="ltr"
            phx-debounce="300"
          />
          <.input
            field={@form[:ivr_id]}
            type="select"
            label={gettext("IVR menu")}
            prompt={gettext("All")}
            options={@menus}
          />
          <.input
            field={@form[:status]}
            type="select"
            label={gettext("State")}
            prompt={gettext("All")}
            options={Enum.map(Call.statuses(), &{ReachParts.status_label(&1), &1})}
          />
          <.input
            field={@form[:outcome]}
            type="select"
            label={gettext("Result")}
            prompt={gettext("All")}
            options={Enum.map(Call.outcomes(), &{ReachParts.outcome_label(&1), &1})}
          />
        </div>
      </.form>

      <div
        :if={@calls == []}
        id="no-reach-calls"
        class="rounded-[12px] border border-dashed border-hairline bg-base-100/60 px-6 py-10 text-center text-sm text-muted"
      >
        {gettext("No calls found.")}
      </div>
      <.table :if={@calls != []} id="reach-calls" rows={@calls} row_id={&"reach-#{&1.id}"}>
        <:col :let={c} label={gettext("Call")}>
          <.link navigate={~p"/app/reach/calls/#{c.id}"} class="hover:underline">
            <ReachParts.number call={c} />
          </.link>
          <span class="block text-xs text-muted" dir="ltr">{shown(c, @timezone)}</span>
        </:col>
        <:col :let={c} label={gettext("IVR menu")}>{menu_name(@menus, c.ivr_id)}</:col>
        <:col :let={c} label={gettext("Your reference")}>
          <span class="break-all" dir="ltr">{c.external_id || "—"}</span>
        </:col>
        <:col :let={c} label={gettext("Result")}>
          <ReachParts.state call={c} />
          <p :if={ReachParts.reason(c.reason)} class="text-xs text-muted mt-1" dir="auto">
            {ReachParts.reason(c.reason)}
          </p>
          <p :if={c.due_at} class="text-xs text-muted mt-1">
            {gettext("From %{time}", time: local_time(c.due_at, @timezone, :datetime))}
          </p>
        </:col>
        <:col :let={c} label={gettext("Keys")}>
          <span class="tabular-nums" dir="ltr">{ReachParts.keys(c)}</span>
        </:col>
        <:col :let={c} label={gettext("Tries")}>
          <span class="tabular-nums">{length(c.tried_at)}</span>
        </:col>
        <:action :let={c}>
          <button
            :if={c.due_at}
            type="button"
            phx-click="cancel_call"
            phx-value-id={c.id}
            id={"cancel-#{c.id}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Cancel the call to %{number}?", number: c.number)}
          >
            <.icon name="hero-x-mark" class="size-4" /> {gettext("Cancel")}
          </button>
        </:action>
      </.table>
      <div :if={@page > 1 or @more} class="join">
        <.link
          :if={@page > 1}
          patch={~p"/app/reach?#{Map.put(@filters, "page", @page - 1)}"}
          class="join-item btn btn-sm"
        >
          <.icon name="hero-chevron-left" class="size-4 rtl:rotate-180" /> {gettext("Newer")}
        </.link>
        <.link
          :if={@more}
          patch={~p"/app/reach?#{Map.put(@filters, "page", @page + 1)}"}
          class="join-item btn btn-sm"
          id="older"
        >
          {gettext("Older")} <.icon name="hero-chevron-right" class="size-4 rtl:rotate-180" />
        </.link>
      </div>
    </Layouts.app>
    """
  end
end
