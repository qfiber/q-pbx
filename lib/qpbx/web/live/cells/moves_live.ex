defmodule QPBX.Web.Cells.MovesLive do
  @moduledoc """
  On a directory, for a platform admin: the companies that move or moved from one cell to another (`/platform/cells/moves`,
  `docs/MOVES.md`), and starting a move (`/new/:organization`). One of them: `QPBX.Web.Cells.MoveLive`.
  """
  use QPBX.Web, :live_view
  alias QPBX.Directory
  alias QPBX.Web.Cells.MoveParts

  @again 5_000

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, moves: [], place: nil)}

  @impl true
  def handle_params(%{"organization" => id}, _url, socket) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %{^id => place} <- Directory.company_places([id]) do
      cells = for c <- Directory.joined_cells(), c.name != place.cell, do: c.name
      title = gettext("Move %{name}", name: place.name)
      {:noreply, assign(socket, page_title: title, organization: id, place: place, cells: cells)}
    else
      _ -> {:noreply, push_navigate(socket, to: ~p"/platform/cells/companies")}
    end
  end

  def handle_params(_params, _url, socket) do
    if connected?(socket), do: Process.send_after(self(), :again, @again)
    {:noreply, socket |> assign(page_title: gettext("Moves between cells")) |> load()}
  end

  defp load(socket) do
    moves = Directory.list_moves()
    places = moves |> Enum.map(& &1.organization_id) |> Enum.uniq() |> Directory.company_places()
    assign(socket, moves: moves, places: places)
  end

  @impl true
  def handle_info(:again, socket) do
    Process.send_after(self(), :again, @again)
    {:noreply, load(socket)}
  end

  @impl true
  def handle_event("start", %{"move" => %{"cell" => cell}}, socket) do
    %{organization: id, current_account: actor} = socket.assigns

    case Directory.start_move(id, cell, actor) do
      {:ok, move} ->
        {:noreply, push_navigate(socket, to: ~p"/platform/cells/moves/#{move.id}")}

      {:error, :busy} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           gettext(
             "It moves already, or another organization moves between these two cells. One at a time."
           )
         )}

      {:error, :old_copy} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           gettext(
             "The cell it came from still has a copy of it. Remove that copy on the page of the earlier move first."
           )
         )}

      {:error, _} ->
        {:noreply,
         put_flash(socket, :error, gettext("Not started: the organization or the cell changed."))}
    end
  end

  @impl true
  def render(%{live_action: :new} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@page_title}
        <:subtitle>{gettext("It is in the cell %{cell} now.", cell: @place.cell)}</:subtitle>
      </.header>
      <.form for={%{}} as={:move} id="start-move" phx-submit="start" class="max-w-2xl">
        <.input
          type="select"
          name="move[cell]"
          id="move_cell"
          value={List.first(@cells)}
          label={gettext("To the cell")}
          options={@cells}
          required
        />
        <ul class="list-disc ps-5 space-y-1 text-sm my-4">
          <li>
            {gettext(
              "It is copied first, while it works as always. That can take hours, and you can cancel it."
            )}
          </li>
          <li>
            {gettext("Then you choose when to switch: it is paused for a few minutes at most.")}
          </li>
          <li>
            {gettext(
              "Its address, numbers, passwords, recordings and voicemail stay as they are. Its people sign in again."
            )}
          </li>
          <li>{gettext("You will have to change DNS records for its address.")}</li>
        </ul>
        <.button variant="primary" disabled={@cells == []}>{gettext("Start copying")}</.button>
      </.form>
    </Layouts.app>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@page_title}
        <:subtitle>
          {gettext("To move an organization, choose Move next to it in the list of organizations.")}
        </:subtitle>
        <:actions>
          <.link navigate={~p"/platform/cells/companies"} class="btn btn-ghost btn-sm">
            {gettext("All organizations")}
          </.link>
        </:actions>
      </.header>
      <p :if={@moves == []} class="text-muted py-6" id="no-moves">{gettext("Nothing here yet.")}</p>
      <.table :if={@moves != []} id="moves-list" rows={@moves} row_id={&"move-#{&1.id}"}>
        <:col :let={m} label={gettext("Organization")}>
          <span class="font-semibold" dir="ltr">{MoveParts.name(@places, m)}</span>
        </:col>
        <:col :let={m} label={gettext("From")}><span dir="ltr">{m.from_cell.name}</span></:col>
        <:col :let={m} label={gettext("To")}><span dir="ltr">{m.to_cell.name}</span></:col>
        <:col :let={m} label={gettext("State")}><MoveParts.state move={m} /></:col>
        <:col :let={m} label={gettext("Started")}>{local_time(m.inserted_at, nil, :datetime)}</:col>
        <:action :let={m}>
          <.link navigate={~p"/platform/cells/moves/#{m.id}"} class="btn btn-sm">
            {pgettext("button", "Open")}
          </.link>
        </:action>
      </.table>
    </Layouts.app>
    """
  end
end
