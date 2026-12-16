defmodule QPBX.Web.Tenant.ReachOptOutsLive do
  @moduledoc """
  Tenant admin: the numbers Reach does not call again (`/app/reach/opt-outs`, #44), added by a
  menu key, here or through the API.
  """
  use QPBX.Web, :live_view
  alias QPBX.Reach

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: gettext("Do not call again"),
       timezone: QPBX.Core.my_tenant(socket.assigns.current_scope).timezone
     )
     |> load()}
  end

  defp load(socket),
    do:
      assign(socket,
        opt_outs: Reach.list_opt_outs(socket.assigns.current_scope),
        form: to_form(Reach.change_opt_out(), as: :opt_out)
      )

  @impl true
  def handle_event("add", %{"opt_out" => params}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Reach.add_opt_out(scope, params, "portal", actor) do
      {:ok, o} ->
        {:noreply,
         socket |> put_flash(:info, gettext("%{name} added.", name: o.number)) |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate), as: :opt_out))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Reach.remove_opt_out(scope, id, actor) do
      {:ok, o} ->
        {:noreply,
         socket |> put_flash(:info, gettext("%{name} removed.", name: o.number)) |> load()}

      # Removed meanwhile.
      {:error, :not_found} ->
        {:noreply, load(socket)}
    end
  end

  defp source_label("menu"), do: gettext("A key pressed in a menu")
  defp source_label("portal"), do: gettext("Added here")
  defp source_label("api"), do: gettext("Added through the API")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Do not call again")}
        <:subtitle>
          {gettext(
            "Reach never calls these numbers. A key of any IVR menu can add whoever presses it: tick it on the menu's page."
          )}
        </:subtitle>
        <:actions>
          <.link navigate={~p"/app/reach/settings"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("Reach")}
          </.link>
        </:actions>
      </.header>

      <.form for={@form} id="opt-out-form" phx-submit="add">
        <div class="grid sm:grid-cols-[1fr_auto] gap-x-4 items-end">
          <.input field={@form[:number]} label={gettext("Phone number")} dir="ltr" required />
          <.button variant="primary" class="mb-2">{gettext("Add")}</.button>
        </div>
      </.form>

      <.live_component
        module={PagedTable}
        id="opt-outs"
        rows={@opt_outs}
        search={& &1.number}
        placeholder={gettext("Search numbers")}
        empty={gettext("No numbers yet.")}
      >
        <:col :let={o} label={gettext("Phone number")}>
          <span class="font-semibold tabular-nums" dir="ltr">{o.number}</span>
        </:col>
        <:col :let={o} label={gettext("How")}>{source_label(o.source)}</:col>
        <:col :let={o} label={gettext("When")}>
          <span dir="ltr">{local_time(o.inserted_at, @timezone)}</span>
        </:col>
        <:action :let={o}>
          <.link
            phx-click="delete"
            phx-value-id={o.id}
            id={"delete-#{o.id}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Remove %{name}? Reach can call it again.", name: o.number)}
          >
            <.icon name="hero-trash" class="size-4" /> {gettext("Remove")}
          </.link>
        </:action>
      </.live_component>
    </Layouts.app>
    """
  end
end
