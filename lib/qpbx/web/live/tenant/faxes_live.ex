defmodule QPBX.Web.Tenant.FaxesLive do
  @moduledoc """
  The fax inbox (`/app/faxes`, `QPBX.Fax`): received faxes newest first, with the sender (its
  number and its machine's station id), the box, the pages and the result; a failed fax says
  why. Each opens as a PDF or downloads (`QPBX.Web.FaxController`). Admins see every box and
  remove faxes; users see the boxes that name them. New faxes appear as they arrive.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: QPBX.Events.subscribe(QPBX.Events.FaxReceived)
    %{current_scope: scope, current_account: user} = socket.assigns

    {:ok,
     socket
     |> assign(
       page_title: gettext("Faxes"),
       boxes: Core.visible_fax_boxes(scope, user),
       admin: Core.User.role(user) == "tenant_admin",
       filters: %{},
       tz: user.tenant.timezone
     )
     |> load()}
  end

  defp load(socket) do
    %{current_scope: scope, current_account: user, filters: f} = socket.assigns
    assign(socket, faxes: QPBX.Fax.list(scope, user, f, limit: 200))
  end

  @impl true
  def handle_event("filter", %{"f" => f}, socket),
    do: {:noreply, socket |> assign(filters: Map.take(f, ~w(box status))) |> load()}

  def handle_event("delete", %{"id" => id}, %{assigns: %{admin: true}} = socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case QPBX.Fax.delete(scope, id, actor) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, gettext("Fax removed.")) |> load()}
      _ -> {:noreply, put_flash(socket, :error, gettext("That fax could not be removed."))}
    end
  end

  def handle_event("delete", _, socket), do: {:noreply, socket}

  @impl true
  def handle_info({:event, %QPBX.Events.FaxReceived{tenant_id: tid}}, socket) do
    if tid == socket.assigns.current_scope.tenant_id,
      do: {:noreply, load(socket)},
      else: {:noreply, socket}
  end

  def handle_info(_, socket), do: {:noreply, socket}

  defp box_name(boxes, id) do
    case Enum.find(boxes, &(&1.id == id)) do
      nil -> "—"
      b -> b.name
    end
  end

  defp local(dt, tz) do
    case DateTime.shift_zone(dt, tz || "Etc/UTC") do
      {:ok, l} -> Calendar.strftime(l, "%Y-%m-%d %H:%M")
      _ -> Calendar.strftime(dt, "%Y-%m-%d %H:%M UTC")
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      locale={@locale}
      current_account={@current_account}
      unread={assigns[:unread]}
      idle_timeout={@idle_timeout}
    >
      <.header>
        {gettext("Faxes")}
        <:subtitle>
          {gettext("Faxes your fax boxes received. Each one is also emailed to the box's recipients.")}
        </:subtitle>
        <:actions :if={@admin}>
          <.link navigate={~p"/app/fax-boxes"} class="btn btn-ghost btn-sm">
            <.icon name="hero-printer" class="size-4" /> {gettext("Fax boxes")}
          </.link>
        </:actions>
      </.header>

      <.form for={%{}} as={:f} id="fax-filter" phx-change="filter" class="flex flex-wrap gap-3 mb-4">
        <select name="f[box]" class="select select-sm">
          <option value="">{gettext("All fax boxes")}</option>
          <option :for={b <- @boxes} value={b.id} selected={@filters["box"] == b.id}>{b.name}</option>
        </select>
        <select name="f[status]" class="select select-sm">
          <option value="">{gettext("Received and failed")}</option>
          <option value="received" selected={@filters["status"] == "received"}>
            {gettext("Received")}
          </option>
          <option value="failed" selected={@filters["status"] == "failed"}>
            {gettext("Failed")}
          </option>
        </select>
      </.form>

      <p :if={@faxes == []} class="text-sm text-muted" id="no-faxes">{gettext("No faxes yet.")}</p>

      <div
        :if={@faxes != []}
        class="rounded-[12px] border border-hairline bg-base-100 shadow-card overflow-x-auto"
      >
        <table class="table" id="faxes">
          <thead>
            <tr>
              <th>{gettext("Received")}</th>
              <th>{gettext("From")}</th>
              <th>{gettext("Fax box")}</th>
              <th>{gettext("Pages")}</th>
              <th>{gettext("Result")}</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={f <- @faxes} id={"fax-#{f.id}"}>
              <td class="whitespace-nowrap tabular-nums">{local(f.received_at, @tz)}</td>
              <td>
                <span dir="ltr">{f.remote_number || "—"}</span>
                <span :if={f.remote_station} class="block text-xs text-muted" dir="ltr">
                  {f.remote_station}
                </span>
              </td>
              <td>{box_name(@boxes, f.fax_box_id)}</td>
              <td class="tabular-nums">{f.pages}</td>
              <td>
                <.chip tone={if f.status == "received", do: :ok, else: :danger}>
                  {if f.status == "received", do: gettext("Received"), else: gettext("Failed")}
                </.chip>
                <span :if={f.status == "failed" and f.result_text} class="block text-xs text-muted">
                  {f.result_text}
                </span>
              </td>
              <td class="whitespace-nowrap text-end">
                <a
                  :if={f.storage_key}
                  href={~p"/app/faxes/#{f.id}/document"}
                  target="_blank"
                  rel="noopener"
                  class="btn btn-ghost btn-xs"
                  id={"view-#{f.id}"}
                >
                  <.icon name="hero-eye" class="size-4" /> {gettext("View")}
                </a>
                <a
                  :if={f.storage_key}
                  href={~p"/app/faxes/#{f.id}/document?#{%{download: 1}}"}
                  class="btn btn-ghost btn-xs"
                >
                  <.icon name="hero-arrow-down-tray" class="size-4" /> PDF
                </a>
                <button
                  :if={@admin}
                  type="button"
                  phx-click="delete"
                  phx-value-id={f.id}
                  class="btn btn-ghost btn-xs text-error"
                  data-confirm={gettext("Remove this fax?")}
                >
                  <.icon name="hero-trash" class="size-4" />
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </Layouts.app>
    """
  end
end
