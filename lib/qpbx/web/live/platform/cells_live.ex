defmodule QPBX.Web.Platform.CellsLive do
  @moduledoc "On the directory (`/platform/cells`): the cells that joined, each to be opened with a pass (`CellController`)."
  use QPBX.Web, :live_view
  alias QPBX.Directory

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, page_title: gettext("Cells"), cells: Directory.joined_cells())}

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
        <:action :let={c}>
          <.link
            href={~p"/platform/cells/#{c.name}/open"}
            method="post"
            id={"open-#{c.name}"}
            class="btn btn-primary btn-sm"
          >
            {gettext("Open")}
          </.link>
        </:action>
      </.table>
    </Layouts.app>
    """
  end
end
