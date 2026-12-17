defmodule QPBX.Web.Tenant.WakeupsLive do
  @moduledoc """
  Tenant admin: wake-up calls (`/app/wakeups`, #52), the front desk's page. Every extension's
  wake-up (set here, by the API or by `*68` from its phone) with its next attempt and how the
  last one ended, kept up to date from wake-up events; set, change and cancel. The same as
  `/v1/wakeups`.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Telephony}
  alias QPBX.Events.WakeupEvent

  @blank %{"extension_id" => "", "at" => "07:00", "daily" => "false"}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: QPBX.Events.subscribe(WakeupEvent)
    exts = Core.list_extensions(socket.assigns.current_scope)

    {:ok,
     socket
     |> assign(
       page_title: gettext("Wake-up calls"),
       exts: exts,
       names: Map.new(exts, &{&1.id, "#{&1.number} #{&1.name}"}),
       form: to_form(@blank, as: :wakeup)
     )
     |> load()}
  end

  defp load(socket),
    do: assign(socket, wakeups: Telephony.list_wakeups(socket.assigns.current_scope))

  @impl true
  def handle_info({:event, %WakeupEvent{tenant_id: tid}}, socket) do
    if tid == socket.assigns.current_scope.tenant_id,
      do: {:noreply, load(socket)},
      else: {:noreply, socket}
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  @impl true
  def handle_event("save", %{"wakeup" => attrs}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Telephony.set_wakeup(scope, attrs["extension_id"], Map.take(attrs, ~w(at daily)), actor) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Wake-up call set."))
         |> assign(form: to_form(@blank, as: :wakeup))
         |> load()}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, gettext("Choose an extension."))}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("Enter the time as hours and minutes."))}
    end
  end

  def handle_event("cancel", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    Telephony.cancel_wakeup(scope, id, actor)
    {:noreply, socket |> put_flash(:info, gettext("Wake-up call cancelled.")) |> load()}
  end

  defp result("confirmed"), do: {:ok, gettext("Confirmed")}
  defp result("snoozed"), do: {:warm, gettext("Snoozed")}
  defp result("failed"), do: {:danger, gettext("Not confirmed")}
  defp result(_), do: nil

  attr :result, :string, default: nil

  defp last(assigns) do
    ~H"""
    <.chip :if={result(@result)} tone={elem(result(@result), 0)}>{elem(result(@result), 1)}</.chip>
    """
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, settings: Core.call_settings(assigns.current_scope))

    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Wake-up calls")}
        <:subtitle>
          {gettext(
            "At the time, the extension's phones ring: 1 confirms, 5 snoozes for 10 minutes. Not confirmed, it is tried %{tries} times in all, %{minutes} minutes apart, then the company's admins get an alert. Guests set their own by dialling %{code}.",
            code: Core.feature_codes(@current_scope)["wakeup"],
            tries: @settings.wakeup_tries,
            minutes: @settings.wakeup_retry_minutes
          )}
        </:subtitle>
      </.header>

      <.form for={@form} id="wakeup-form" phx-submit="save">
        <.section title={gettext("Set a wake-up call")} icon="hero-bell-alert">
          <div class="grid sm:grid-cols-3 gap-x-4 items-end">
            <.input
              field={@form[:extension_id]}
              type="select"
              label={gettext("Extension")}
              prompt={gettext("Choose…")}
              options={Enum.map(@exts, &{"#{&1.number} #{&1.name}", &1.id})}
            />
            <.input field={@form[:at]} type="time" label={gettext("Time")} dir="ltr" />
            <.input field={@form[:daily]} type="checkbox" label={gettext("Every day")} />
          </div>
          <p class="text-sm text-muted">
            {gettext("An extension has one wake-up call: setting another changes it.")}
          </p>
        </.section>
        <.form_actions>
          <.button variant="primary">{gettext("Set")}</.button>
        </.form_actions>
      </.form>

      <.live_component
        module={PagedTable}
        id="wakeups"
        rows={@wakeups}
        empty={gettext("No wake-up calls.")}
      >
        <:col :let={w} label={gettext("Extension")}>{@names[w.extension_id]}</:col>
        <:col :let={w} label={gettext("Time")}>
          <span dir="ltr" class="tabular-nums">{Calendar.strftime(w.at, "%H:%M")}</span>
        </:col>
        <:col :let={w} label={gettext("Repeats")}>
          {if w.daily, do: gettext("Every day"), else: gettext("Once")}
        </:col>
        <:col :let={w} label={gettext("Next call")}>
          <span :if={w.next_at} dir="ltr">
            {local_time(w.next_at, @current_account.tenant.timezone, "%d/%m %H:%M")}
          </span>
          <span :if={w.calling_at} class="text-muted">{gettext("ringing")}</span>
          <span :if={!w.next_at and !w.calling_at}>—</span>
        </:col>
        <:col :let={w} label={gettext("Last")}>
          <.last result={w.last_result} />
          <span :if={w.last_at} class="text-sm text-muted" dir="ltr">
            {local_time(w.last_at, @current_account.tenant.timezone, "%d/%m %H:%M")}
          </span>
        </:col>
        <:action :let={w}>
          <.button
            id={"cancel-#{w.id}"}
            phx-click="cancel"
            phx-value-id={w.id}
            data-confirm={gettext("Cancel this wake-up call?")}
            class="btn btn-sm btn-ghost"
          >
            {gettext("Cancel")}
          </.button>
        </:action>
      </.live_component>
    </Layouts.app>
    """
  end
end
