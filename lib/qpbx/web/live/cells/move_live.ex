defmodule QPBX.Web.Cells.MoveLive do
  @moduledoc """
  On a directory, for a platform admin: one company's move from cell to cell (`/platform/cells/moves/:id`), read again every few
  seconds: how far it is, what stands in the way, what to do outside, the switch, and after it the phones and the old copy.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Directory}
  alias QPBX.Core.LocalDay
  alias QPBX.Web.Cells.MoveParts

  @again 3_000

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket), do: Process.send_after(self(), :again, @again)

    socket =
      assign(socket,
        id: id,
        page_title: gettext("Move between cells"),
        zone: Core.platform_settings().default_timezone,
        typed: %{},
        keep_days: Core.platform_limits().move_keep_days
      )

    case find(id) do
      nil -> {:ok, push_navigate(socket, to: ~p"/platform/cells/moves")}
      move -> {:ok, with_move(socket, move)}
    end
  end

  defp find(id), do: Enum.find(Directory.list_moves(), &(&1.id == id))

  defp with_move(socket, move) do
    socket
    |> assign(
      move: move,
      name: MoveParts.name(Directory.company_places([move.organization_id]), move),
      # Without a trunk chosen for each, which the form asks for.
      stands: for(%{code: c} <- Directory.move_blocked(move), c != "trunks", do: c)
    )
    |> assign_new(:form, fn -> to_form(Directory.change_move(move), as: :switch) end)
  end

  @impl true
  def handle_info(:again, socket) do
    Process.send_after(self(), :again, @again)
    {:noreply, with_move(socket, find(socket.assigns.id))}
  end

  @impl true
  def handle_event("typed", %{"switch" => params}, socket) do
    form = to_form(Directory.change_move(socket.assigns.move, attrs(socket, params)), as: :switch)
    {:noreply, assign(socket, typed: params, form: form)}
  end

  def handle_event("switch", %{"switch" => params}, socket) do
    %{move: move, current_account: actor} = socket.assigns
    socket = assign(socket, typed: params)

    case Directory.switch_move(move.id, attrs(socket, params), actor) do
      {:ok, _} ->
        {:noreply, again(socket)}

      {:error, {:blocked, blocked}} ->
        names = for %{code: "trunks", names: names} <- blocked, name <- names, do: name

        text =
          if names == [],
            do: gettext("Not yet: see what stands in the way."),
            else:
              gettext("Choose the new cell's trunk for: %{names}.", names: Enum.join(names, ", "))

        {:noreply, socket |> put_flash(:error, text) |> again()}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: to_form(cs, as: :switch, action: :validate))}

      {:error, :not_found} ->
        {:noreply, again(socket)}
    end
  end

  def handle_event("cancel", _params, socket) do
    case Directory.cancel_move(socket.assigns.id, socket.assigns.current_account) do
      {:ok, _} ->
        {:noreply, again(socket)}

      {:error, _} ->
        {:noreply,
         socket |> put_flash(:error, gettext("Too late: it is in the new cell.")) |> again()}
    end
  end

  def handle_event("remove_copy", _params, socket) do
    Directory.remove_move_copy(socket.assigns.id, socket.assigns.current_account)
    {:noreply, again(socket)}
  end

  defp again(socket), do: with_move(socket, find(socket.assigns.id))

  # The time is the platform's; none, or one that cannot be read, is now.
  defp attrs(socket, params) do
    trunks =
      for {theirs, ours} <- params["trunks"] || %{}, ours != "", into: %{}, do: {theirs, ours}

    params
    |> Map.take(~w(wait_minutes end_calls pause_minutes))
    |> Map.put("trunks", trunks)
    |> then(fn attrs ->
      case NaiveDateTime.from_iso8601("#{params["begin_at"]}:00") do
        {:ok, t} ->
          at =
            LocalDay.at(NaiveDateTime.to_date(t), NaiveDateTime.to_time(t), socket.assigns.zone)

          Map.put(attrs, "begin_at", at)

        _ ->
          attrs
      end
    end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Move %{name}", name: @name)}
        <:subtitle>
          {gettext("From the cell %{from} to the cell %{to}.",
            from: @move.from_cell.name,
            to: @move.to_cell.name
          )} <MoveParts.state move={@move} />
        </:subtitle>
        <:actions>
          <.button
            :if={@move.state in ~w(preparing moving)}
            type="button"
            phx-click="cancel"
            id="cancel-move"
            class="btn btn-ghost btn-sm text-error"
            data-confirm={
              gettext("Cancel this move? It goes on in the old cell, and what was copied is removed.")
            }
          >
            {gettext("Cancel the move")}
          </.button>
          <.link navigate={~p"/platform/cells/moves"} class="btn btn-ghost btn-sm">
            {gettext("All moves")}
          </.link>
        </:actions>
      </.header>

      <div
        :if={@move.problem && @move.state == "preparing"}
        id="problem"
        role="alert"
        class="alert alert-warning text-sm mb-4"
      >
        <p>
          {gettext("The last try did not switch it, and it goes on in the old cell. The reason:")}
          <span class="block break-words" dir="ltr">{@move.problem}</span>
        </p>
      </div>

      <div class="divide-y divide-base-300">
        <MoveParts.copying :if={@move.state in ~w(preparing moving)} move={@move} />
        <MoveParts.in_the_way :if={@move.state == "preparing"} stands={@stands} move={@move} />
        <MoveParts.outside :if={@move.state != "cancelled"} move={@move} />

        <.section
          :if={@move.state == "preparing" && @move.begin_at}
          title={gettext("The switch is planned")}
          icon="hero-clock"
        >
          <p id="planned" class="text-sm">
            {gettext("It begins on %{time}. To change that, send the form below again.",
              time: local_time(@move.begin_at, nil, :datetime)
            )}
          </p>
        </.section>

        <.section
          :if={@move.state == "preparing"}
          title={gettext("Switch")}
          icon="hero-arrows-right-left"
          hint={
            gettext(
              "Calls out and in are refused during the pause, except emergency calls. Choose a quiet hour."
            )
          }
        >
          <.form for={@form} id="switch-form" phx-change="typed" phx-submit="switch" class="max-w-2xl">
            <.input
              :for={t <- @move.old_said["trunks"] || []}
              type="select"
              name={"switch[trunks][#{t["id"]}]"}
              id={"trunk-#{t["id"]}"}
              label={gettext("In place of the trunk %{name}", name: t["name"])}
              prompt={gettext("Choose")}
              options={for n <- @move.said["trunks"] || [], do: {n["name"], n["id"]}}
              value={get_in(@typed, ["trunks", t["id"]]) || @move.trunks[t["id"]]}
            />
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input
                type="datetime-local"
                name="switch[begin_at]"
                id="switch_begin_at"
                value={@typed["begin_at"]}
                label={gettext("Begin at (%{zone}; empty: now)", zone: @zone)}
                dir="ltr"
              />
              <.input
                field={@form[:wait_minutes]}
                type="number"
                min="0"
                max="1440"
                label={gettext("Wait for its calls to end, minutes (0 to 1440)")}
              />
              <.input
                field={@form[:pause_minutes]}
                type="number"
                min="1"
                max="120"
                label={gettext("Longest pause, minutes (1 to 120); then it goes on in the old cell")}
              />
            </div>
            <.input
              field={@form[:end_calls]}
              type="checkbox"
              label={gettext("End its calls after the wait (otherwise the try is given up)")}
            />
            <.button variant="primary" class="mt-2" disabled={@stands != []}>
              {gettext("Switch")}
            </.button>
          </.form>
        </.section>

        <MoveParts.switching :if={@move.state == "moving"} move={@move} />
        <MoveParts.after_it :if={@move.state == "moved"} move={@move} keep_days={@keep_days} />
      </div>
    </Layouts.app>
    """
  end
end
