defmodule QPBX.Web.Account.AlertLive do
  @moduledoc """
  One alert, which the directory's page over all cells opens in its cell (`/platform/alerts/:id`); for a reseller's admin
  one of its companies' that their admins are told of (`/reseller/alerts/:id`). To acknowledge and resolve; on a directory
  one that a cell told leads to the cell for that.
  """
  use QPBX.Web, :live_view

  import QPBX.Web.Account.NotificationsLive,
    only: [category_label: 1, severity_label: 1, state_label: 1]

  alias QPBX.{Core, Notify}
  alias QPBX.Notify.Catalogue
  alias QPBX.Web.CellsParts

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    platform? = socket.assigns.current_scope.kind == :platform

    {list, back} =
      if platform?,
        do: {~p"/platform/alerts", gettext("Alerts")},
        else: {~p"/reseller/notifications", gettext("Notifications")}

    socket = socket |> assign(page_title: gettext("Alert"), list: list, back: back) |> load(id)

    if socket.assigns.alert,
      do: {:ok, socket},
      else:
        {:ok,
         socket
         |> put_flash(:error, gettext("This alert is no longer here."))
         |> push_navigate(to: list)}
  end

  defp load(%{assigns: %{current_scope: scope}} = socket, id) do
    alert =
      with %{} = a <- Notify.get_alert(scope, id),
           true <- scope.kind == :platform or a.kind in Catalogue.for_company_admins(),
           do: a,
           else: (_ -> nil)

    assign(socket, alert: alert, company: alert && company(alert.tenant_id))
  end

  defp company(nil), do: nil
  defp company(id), do: Core.tenant_names([id], nil)[id]

  @impl true
  def handle_event("acknowledge", _, socket),
    do: change(socket, &Notify.acknowledge_alert/3, gettext("Acknowledged."))

  def handle_event("resolve", _, socket),
    do: change(socket, &Notify.resolve_alert/3, gettext("Resolved."))

  defp change(socket, change, message) do
    %{current_scope: scope, current_account: account, alert: alert} = socket.assigns

    socket =
      case change.(scope, alert.id, account) do
        {:ok, _} -> put_flash(socket, :info, message)
        # Done by someone else meanwhile, as the page then shows.
        {:error, _} -> socket
      end

    {:noreply, load(socket, alert.id)}
  end

  @impl true
  def render(assigns) do
    {title, message} =
      if assigns.alert, do: Notify.alert_text(assigns.alert, assigns.locale), else: {nil, nil}

    assigns = assign(assigns, title: title, message: message)

    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <section :if={@alert} id="alert">
        <.header>
          <span dir="auto">{@title}</span>
          <:subtitle>
            <span :if={@company} dir="auto">{@company} ·</span>
            <span dir="ltr">{local_time(@alert.inserted_at, nil, :datetime)}</span>
          </:subtitle>
          <:actions>
            <.link navigate={@list} class="btn btn-ghost btn-sm">
              <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {@back}
            </.link>
            <CellsParts.open_alert alert={@alert} scope={@current_scope} id="open-cell" />
            <.button
              :if={@alert.state == "open" and not Notify.cell_alert?(@alert)}
              phx-click="acknowledge"
              id="acknowledge"
            >
              {gettext("Acknowledge")}
            </.button>
            <.button
              :if={@alert.state != "resolved" and not Notify.cell_alert?(@alert)}
              phx-click="resolve"
              id="resolve"
            >
              {gettext("Resolve")}
            </.button>
          </:actions>
        </.header>
        <p class="flex flex-wrap gap-2 mb-4">
          <.chip tone={state_tone(@alert.state)}>{state_label(@alert.state)}</.chip>
          <.chip tone={severity_tone(@alert.severity)}>{severity_label(@alert.severity)}</.chip>
          <.chip tone={:plain}>{category_label(@alert.category)}</.chip>
          <.chip :if={@alert.count > 1} tone={:plain}>×{@alert.count}</.chip>
        </p>
        <p class="whitespace-pre-line break-words" dir="auto">{@message}</p>
      </section>
    </Layouts.app>
    """
  end
end
