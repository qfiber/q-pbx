defmodule QPBX.Web.Platform.CellsLive do
  @moduledoc """
  On the directory (`/platform/cells`): the cells that joined with the health of their servers, asked again every few
  seconds, each to be opened with a pass (`CellController`), and inviting another.
  """
  use QPBX.Web, :live_view
  alias QPBX.Directory
  alias QPBX.Directory.Cell
  alias QPBX.Web.{CellsParts, Health}
  alias QPBX.Web.Platform.HealthLive

  # As often as a cell checks itself.
  @again 10_000

  @impl true
  def mount(_params, _session, socket),
    do:
      {:ok,
       socket
       |> assign(page_title: gettext("Cells"), health: nil, token: nil)
       |> assign(new?: Directory.there() == [], form: invitation(%Cell{}))
       |> load()}

  defp invitation(cell_or_changes),
    do: cell_or_changes |> Ecto.Changeset.change() |> to_form(as: :invitation)

  @impl true
  def handle_event("invite", %{"invitation" => %{"name" => name} = params}, socket) do
    known = if params["first"] == "true", do: :first_cell, else: false

    case Directory.invite_cell(params, socket.assigns.current_account, known) do
      {:ok, cell, token} ->
        {:noreply,
         assign(socket, token: %{cell: cell.name, token: token}, form: invitation(%Cell{}))}

      {:error, {:removed, _}} ->
        {:noreply,
         refused(socket, gettext("%{name} is a removed cell. Choose another name.", name: name))}

      {:error, {:not_new, there}} ->
        text =
          gettext("Only a new directory takes a first cell; here are already %{there}.",
            there: Enum.map_join(there, ", ", fn {kind, count} -> "#{kind(kind)}: #{count}" end)
          )

        {:noreply, socket |> assign(new?: false) |> refused(text)}

      {:error, cs} ->
        {:noreply, assign(socket, token: nil, form: invitation(%{cs | action: :insert}))}
    end
  end

  defp kind("cells"), do: gettext("cells")
  defp kind("plans"), do: gettext("plans")
  defp kind("resellers"), do: gettext("resellers")
  defp kind("prefixes"), do: gettext("prefixes")
  defp kind("destination classes"), do: gettext("kinds of numbers")

  defp refused(socket, text), do: socket |> assign(token: nil) |> put_flash(:error, text)

  defp load(socket) do
    socket
    |> assign(cells: Directory.joined_cells())
    |> CellsParts.ask(fn _scope, by -> Directory.cells_health(by) end)
  end

  @impl true
  def handle_async(:cells, {:ok, health}, socket) do
    Process.send_after(self(), :ask, @again)
    {:noreply, assign(socket, health: health)}
  end

  @impl true
  def handle_info(:ask, socket), do: {:noreply, load(socket)}

  # A newer release's check goes by its own name.
  defp component(name),
    do: Health.components() |> Enum.find(name, &(to_string(&1) == name)) |> HealthLive.component()

  attr :answer, :any, required: true, doc: "nil: not there yet"

  defp health(%{answer: {:ok, health}} = assigns) do
    assigns = assign(assigns, :health, health)

    ~H"""
    <.chip tone={health_tone(@health.status)}>{health_label(@health.status)}</.chip>
    <span :if={@health.failing != []} class="block text-xs max-w-md break-words">
      {Enum.map_join(@health.failing, ", ", &component/1)}
    </span>
    <span class="block text-xs text-muted">
      {ngettext("1 call now", "%{count} calls now", @health.calls)} ·
      <span dir="ltr">{@health.release}</span>
    </span>
    """
  end

  defp health(%{answer: {:error, _}} = assigns) do
    ~H"""
    <.chip tone={:danger}>{gettext("No answer")}</.chip>
    <span class="block text-xs max-w-md break-words" dir="ltr">{elem(@answer, 1)}</span>
    """
  end

  defp health(assigns) do
    ~H"""
    <span class="text-muted">...</span>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Cells")}
        <:subtitle>
          {gettext("Each is a whole installation. Open one to manage it, signed in as you are here.")}
        </:subtitle>
      </.header>
      <p :if={@cells == []} class="text-muted py-6" id="no-cells">{gettext("No cell has joined.")}</p>
      <.table :if={@cells != []} id="cells" rows={@cells} row_id={&"cell-#{&1.name}"}>
        <:col :let={c} label={gettext("Name")}>
          <span class="font-medium" dir="ltr">{c.name}</span>
          <span class="block text-xs text-muted" dir="ltr">{c.address}</span>
        </:col>
        <:col :let={c} label={gettext("Last heard from")}>
          {if c.last_seen_at, do: local_time(c.last_seen_at, nil, :datetime), else: gettext("Never")}
        </:col>
        <:col :let={c} label={gettext("Settings")}>
          <.chip :if={c.last_seen_at && !c.settings_error} tone={:ok}>{gettext("Taken")}</.chip>
          <.chip :if={c.settings_error} tone={:warm}>{gettext("Refused")}</.chip>
          <span :if={c.settings_error} class="block text-xs break-words max-w-md" dir="ltr">
            {c.settings_error}
          </span>
        </:col>
        <:col :let={c} label={gettext("Server health")}>
          <div id={"health-#{c.name}"}><.health answer={@health && @health[c.name]} /></div>
        </:col>
        <:action :let={c}>
          <CellsParts.open
            scope={@current_scope}
            cell={c.name}
            page="health"
            id={"open-health-#{c.name}"}
            class="btn btn-sm"
          >
            {gettext("Server health")}
          </CellsParts.open>
          <.link
            href={~p"/platform/cells/#{c.name}/open"}
            method="post"
            id={"open-#{c.name}"}
            class="btn btn-primary btn-sm"
          >
            {gettext("Open cell")}
          </.link>
        </:action>
      </.table>

      <.section
        title={gettext("Invite a cell")}
        icon="hero-cube-transparent"
        hint={gettext("The token it joins with works once, within a day.")}
      >
        <.form for={@form} id="invite-cell" phx-submit="invite" class="max-w-2xl">
          <div class="grid sm:grid-cols-2 gap-x-4">
            <.input
              field={@form[:name]}
              label={gettext("Name (lower-case letters, digits and dashes)")}
              dir="ltr"
              required
            />
            <.input
              field={@form[:address]}
              label={gettext("Address")}
              placeholder="https://cell-1.example.com"
              dir="ltr"
              required
            />
          </div>
          <div :if={@new?} id="first-cell">
            <.input
              type="checkbox"
              name="invitation[first]"
              id="invitation_first"
              value={false}
              label={gettext("An existing installation that becomes the first cell")}
            />
            <p class="text-sm text-muted">
              {gettext(
                "It hands up its plans, prices, settings and resellers to this directory when it joins. Possible only while the directory is new."
              )}
            </p>
          </div>
          <.button variant="primary" class="mt-2">{gettext("Invite")}</.button>
        </.form>
        <div :if={@token} id="token" class="alert alert-info text-sm mt-4 max-w-2xl block">
          <p>
            {gettext(
              "%{name} is invited. On its server run this command and give it the token, shown only now:",
              name: @token.cell
            )}
          </p>
          <pre class="whitespace-pre-wrap break-all" dir="ltr">sudo qpbx rpc 'QPBX.Release.directory_join("{QPBX.Web.Endpoint.url()}")'</pre>
          <code class="break-all select-all" dir="ltr">{@token.token}</code>
        </div>
      </.section>
    </Layouts.app>
    """
  end
end
