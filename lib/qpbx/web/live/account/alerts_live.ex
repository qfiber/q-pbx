defmodule QPBX.Web.Account.AlertsLive do
  @moduledoc """
  Admins (tenant admins: the tenant's; platform admins: every alert and the platform's
  channels): alerts with filters, acknowledge and resolve, each alert's delivery log with
  resend, a test notification; shared recipients and alert webhooks; for platform admins, the
  mandatory categories.
  """
  use QPBX.Web, :live_view

  import QPBX.Web.Account.NotificationsLive,
    only: [category_label: 1, severity_label: 1, state_label: 1]

  import QPBX.Web.Account.AlertsParts, only: [deliveries: 1, channels: 1]

  alias QPBX.Notify
  alias QPBX.Notify.Catalogue
  alias QPBX.Web.CellsParts

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: gettext("Alerts"),
       filters: %{},
       open: nil,
       secret: nil,
       form: to_form(Notify.change_alert_channel(), as: :channel)
     )
     |> load()}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope

    assign(socket,
      alerts: Notify.list_alerts(scope, socket.assigns.filters),
      channels: Notify.list_alert_channels(scope),
      mandatory: Notify.mandatory_categories(),
      deliveries:
        if(socket.assigns.open,
          do: Notify.list_alert_deliveries(scope, socket.assigns.open),
          else: []
        )
    )
  end

  defp platform?(socket), do: socket.assigns.current_scope.kind == :platform

  @impl true
  def handle_event("filter", %{"f" => f}, socket),
    do: {:noreply, socket |> assign(filters: f) |> load()}

  def handle_event("open", %{"id" => id}, socket),
    do:
      {:noreply,
       socket |> assign(open: if(socket.assigns.open == id, do: nil, else: id)) |> load()}

  def handle_event("acknowledge", %{"id" => id}, socket),
    do:
      change(
        socket,
        Notify.acknowledge_alert(
          socket.assigns.current_scope,
          id,
          socket.assigns.current_account
        ),
        gettext("Acknowledged.")
      )

  def handle_event("resolve", %{"id" => id}, socket),
    do:
      change(
        socket,
        Notify.resolve_alert(socket.assigns.current_scope, id, socket.assigns.current_account),
        gettext("Resolved.")
      )

  def handle_event("resend", %{"id" => id}, socket),
    do:
      change(
        socket,
        Notify.resend_notification(
          socket.assigns.current_scope,
          id,
          socket.assigns.current_account
        ),
        gettext("Sent again.")
      )

  def handle_event("test", %{"test" => %{"category" => c}}, socket),
    do:
      change(
        socket,
        Notify.send_test_notification(
          socket.assigns.current_scope,
          c,
          socket.assigns.current_account
        ),
        gettext("Test notification sent.")
      )

  def handle_event("validate_channel", %{"channel" => p}, socket),
    do:
      {:noreply,
       assign(socket,
         form:
           to_form(
             Map.put(
               Notify.change_alert_channel(%Notify.Alerts.Channel{}, p),
               :action,
               :validate
             ),
             as: :channel
           )
       )}

  def handle_event("add_channel", %{"channel" => p}, socket) do
    case Notify.create_alert_channel(
           socket.assigns.current_scope,
           p,
           socket.assigns.current_account
         ) do
      {:ok, _ch, secret} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Added."))
         |> assign(secret: secret, form: to_form(Notify.change_alert_channel(), as: :channel))
         |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :insert), as: :channel))}
    end
  end

  def handle_event("toggle_channel", %{"id" => id}, socket) do
    ch = Enum.find(socket.assigns.channels, &(&1.id == id))

    change(
      socket,
      Notify.update_alert_channel(
        socket.assigns.current_scope,
        id,
        %{enabled: !(ch && ch.enabled)},
        socket.assigns.current_account
      ),
      gettext("Saved.")
    )
  end

  def handle_event("delete_channel", %{"id" => id}, socket),
    do:
      change(
        socket,
        Notify.delete_alert_channel(
          socket.assigns.current_scope,
          id,
          socket.assigns.current_account
        ),
        gettext("Removed.")
      )

  def handle_event("mandatory", %{"m" => m}, socket) do
    if platform?(socket) do
      cats = Enum.reject(List.wrap(m["categories"]), &(&1 == ""))

      :ok =
        Notify.set_mandatory_categories(
          socket.assigns.current_scope,
          cats,
          socket.assigns.current_account
        )

      {:noreply, socket |> put_flash(:info, gettext("Saved.")) |> load()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("dismiss", _, socket), do: {:noreply, assign(socket, secret: nil)}

  defp change(socket, result, message) do
    case result do
      ok when ok == :ok or elem(ok, 0) == :ok ->
        {:noreply, socket |> put_flash(:info, message) |> load()}

      {:error, :too_many_emails} ->
        text = gettext("This address already got its alert emails of the hour. Try again later.")
        {:noreply, socket |> put_flash(:error, text) |> load()}

      _ ->
        {:noreply, socket |> put_flash(:error, gettext("That could not be done.")) |> load()}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Alerts")}
        <:subtitle>{gettext("Problems and notices, who was told, and how.")}</:subtitle>
      </.header>

      <form id="alert-filter" phx-change="filter" class="flex flex-wrap gap-2">
        <select name="f[state]" class="select select-sm">
          <option value="">{gettext("Any state")}</option>
          <option
            :for={s <- ~w(open acknowledged resolved)}
            value={s}
            selected={@filters["state"] == s}
          >
            {state_label(s)}
          </option>
        </select>
        <select name="f[category]" class="select select-sm">
          <option value="">{gettext("Any category")}</option>
          <option :for={c <- Catalogue.categories()} value={c} selected={@filters["category"] == c}>
            {category_label(c)}
          </option>
        </select>
        <select name="f[severity]" class="select select-sm">
          <option value="">{gettext("Any severity")}</option>
          <option :for={s <- Catalogue.severities()} value={s} selected={@filters["severity"] == s}>
            {severity_label(s)}
          </option>
        </select>
      </form>

      <.live_component
        module={PagedTable}
        id="alerts"
        rows={@alerts}
        row_id={&"a-#{&1.id}"}
        search={&elem(QPBX.Notify.alert_text(&1, @locale), 0)}
        placeholder={gettext("Search alerts")}
        empty={gettext("No alerts. All clear.")}
      >
        <:col :let={a} label={gettext("Alert")}>
          <div class="flex items-center gap-3">
            <span class={[
              "size-2.5 shrink-0 rounded-full",
              case a.severity do
                "critical" -> "bg-error"
                "warning" -> "bg-warning"
                _ -> "bg-secondary"
              end
            ]}>
            </span>
            <div class="min-w-0">
              <span class="font-medium">{elem(QPBX.Notify.alert_text(a, @locale), 0)}</span>
              <.chip :if={a.count > 1} tone={:plain} class="ms-1">×{a.count}</.chip>
              <span class="block text-xs text-muted" dir="ltr">
                {local_time(a.inserted_at, nil, :datetime)}
              </span>
            </div>
          </div>
        </:col>
        <:col :let={a} label={gettext("Severity")}>
          <.chip tone={severity_tone(a.severity)}>{severity_label(a.severity)}</.chip>
        </:col>
        <:col :let={a} label={gettext("State")}>
          <.chip tone={state_tone(a.state)}>{state_label(a.state)}</.chip>
        </:col>
        <:action :let={a}>
          <.link phx-click="open" phx-value-id={a.id} id={"open-#{a.id}"} class="btn btn-ghost btn-xs">
            {gettext("Details")}
          </.link>
        </:action>
        <:action :let={a}>
          <.link
            :if={a.state == "open" and not Notify.cell_alert?(a)}
            phx-click="acknowledge"
            phx-value-id={a.id}
            id={"ack-#{a.id}"}
            class="btn btn-ghost btn-xs"
          >
            {gettext("Acknowledge")}
          </.link>
        </:action>
        <:action :let={a}>
          <.link
            :if={a.state != "resolved" and not Notify.cell_alert?(a)}
            phx-click="resolve"
            phx-value-id={a.id}
            id={"resolve-#{a.id}"}
            class="btn btn-ghost btn-xs text-success"
          >
            {gettext("Resolve")}
          </.link>
          <CellsParts.open_alert alert={a} scope={@current_scope} id={"cell-#{a.id}"} />
        </:action>
      </.live_component>

      <.deliveries :if={@open} deliveries={@deliveries} />

      <form
        id="test-form"
        phx-submit="test"
        class="flex flex-wrap items-end gap-2 rounded-[12px] border border-dashed border-hairline p-4"
      >
        <label class="block">
          <span class="text-sm">{gettext("Send a test notification for")}</span>
          <select name="test[category]" class="select select-sm">
            <option :for={c <- Catalogue.categories()} value={c}>{category_label(c)}</option>
          </select>
        </label>
        <.button id="send-test">{gettext("Send test")}</.button>
      </form>

      <.channels secret={@secret} channels={@channels} form={@form} />

      <.section
        :if={@current_scope.kind == :platform}
        title={gettext("Mandatory categories")}
        icon="hero-lock-closed"
        hint={gettext("People cannot switch these off.")}
      >
        <form id="mandatory-form" phx-submit="mandatory">
          <input type="hidden" name="m[categories][]" value="" />
          <div class="flex flex-wrap gap-x-6 gap-y-2">
            <label
              :for={c <- Catalogue.categories()}
              class="flex items-center gap-2 text-sm cursor-pointer"
            >
              <input
                type="checkbox"
                class="checkbox checkbox-sm checkbox-primary"
                name="m[categories][]"
                value={c}
                id={"mandatory-#{c}"}
                checked={c in @mandatory}
              />
              {category_label(c)}
            </label>
          </div>
          <.form_actions>
            <.button id="save-mandatory" variant="primary">{gettext("Save")}</.button>
          </.form_actions>
        </form>
      </.section>
    </Layouts.app>
    """
  end
end
