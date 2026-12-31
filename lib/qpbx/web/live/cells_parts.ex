defmodule QPBX.Web.CellsParts do
  @moduledoc """
  What the directory's pages over all cells share (`Cells.CompaniesLive`, `Cells.CallsLive`): asking them beside
  the page, the cells that did not answer, and the way into one.
  """
  use QPBX.Web, :html
  import Phoenix.LiveView, only: [cancel_async: 2, connected?: 1, start_async: 3]
  alias QPBX.Core.Scope
  alias QPBX.Directory

  # Paging fast, a person is past a page sooner than this.
  @wait_ms 200

  @doc """
  Asks the cells with `ask` (of the signed-in person's scope and account id) once the page is connected; the page gets the
  answer as `:cells` in `handle_async/3`. What it asked before is of no use any more; after its first question it waits a
  moment, so that one replaced at once asks nobody.
  """
  def ask(socket, ask) do
    %{current_scope: scope, current_account: %{id: by}} = socket.assigns

    wait =
      if socket.assigns[:asked_cells?],
        do: Application.get_env(:qpbx, :cells_wait_ms, @wait_ms),
        else: 0

    if connected?(socket),
      do:
        socket
        |> assign(asked_cells?: true)
        |> cancel_async(:cells)
        |> start_async(:cells, fn ->
          Process.sleep(wait)
          ask.(scope, by)
        end),
      else: socket
  end

  @doc "The cell chosen in a page's address: its name, `:directory` for the directory itself, nil: all."
  def chosen(%{"cell" => "-"}, _cells), do: :directory
  def chosen(%{"cell" => name}, cells), do: if(name in cells, do: name)
  def chosen(_params, _cells), do: nil

  @doc "As it is in the address, where no cell has that name."
  def chosen_name(:directory), do: "-"
  def chosen_name(cell), do: cell

  @doc "The choices of a filter by cell."
  def cell_choices(cells),
    do: [{gettext("All cells"), ""}, {gettext("Directory"), "-"} | Enum.map(cells, &{&1, &1})]

  attr :answer, :map,
    required: true,
    doc: "of `QPBX.Directory.all_companies/1`, nil: not there yet"

  attr :scope, Scope, required: true

  @doc "While the cells are asked, and then those that did not answer; why only for the platform."
  def silent(assigns) do
    ~H"""
    <p :if={!@answer} id="asking-cells" class="text-sm text-muted">
      {gettext("Asking the cells...")}
    </p>
    <div
      :if={@answer && @answer.silent != []}
      id="silent-cells"
      role="alert"
      class="alert alert-warning text-sm mb-4"
    >
      <.icon name="hero-exclamation-triangle" class="size-5" />
      <div>
        {gettext("These cells did not answer, so what is in them is missing here:")}
        <ul>
          <li :for={{name, why} <- @answer.silent} id={"silent-#{name}"}>
            <span class="font-semibold" dir="ltr">{name}</span>
            <bdi :if={@scope.kind == :platform}>{why(why)}</bdi>
          </li>
        </ul>
      </div>
    </div>
    <p
      :if={@answer && @answer.silent == [] && @answer.answered == []}
      id="no-cells"
      class="text-sm text-muted"
    >
      {if @scope.kind == :platform,
        do: gettext("No cell has joined."),
        else: gettext("You cannot be in any cell yet. Ask the platform.")}
    </p>
    """
  end

  @doc "Why a cell did not answer, in the reader's words; what is rare stays as the directory wrote it."
  def why("answered with status " <> status) when status in ~w(502 503 504),
    do: gettext("its app is stopped or starting (status %{status})", status: status)

  def why("no answer in time"), do: gettext("no answer in time")
  def why("unexpected answer"), do: gettext("unexpected answer")

  def why("its release does not know this question"),
    do: gettext("its release is too old for this: upgrade it")

  def why(text), do: text

  @doc "What an empty list says: never that there is nothing while a cell is silent."
  def empty(%{silent: []}), do: gettext("Nothing here yet.")
  def empty(_answer), do: gettext("Nothing in the cells that answered.")

  @doc "The place a page further back begins after, from its address; one that cannot be read is the first page."
  def before(params) do
    case Directory.history_place(params["before"]) do
      {:ok, _} -> params["before"]
      :error -> nil
    end
  end

  @doc "The page at `base` with its filters and `before`; without those that are empty."
  def page_path(base, params) do
    case for {k, v} <- params, v not in [nil, ""], do: {k, v} do
      [] -> base
      query -> base <> "?" <> URI.encode_query(query)
    end
  end

  attr :cell, :string, required: true, doc: "its name, nil: the directory itself"

  def cell_name(assigns) do
    ~H"""
    <span :if={@cell} dir="ltr">{@cell}</span>
    <span :if={!@cell} class="text-muted">{gettext("Directory")}</span>
    """
  end

  attr :scope, Scope, required: true
  attr :row, :map, required: true, doc: "with its `cell`, nil: the directory itself"
  attr :page, :string, required: true, doc: "as for `open/1`"
  attr :of, :string, default: nil, doc: "as for `open/1`"
  attr :own, :string, required: true, doc: "the path of the directory's own page"

  @doc "Opens the page a row is on: in its cell, or here."
  def open_row(assigns) do
    ~H"""
    <.open :if={@row.cell} scope={@scope} cell={@row.cell} page={@page} of={@of} class="btn btn-sm">
      {gettext("Open cell")}
    </.open>
    <.link :if={!@row.cell} navigate={@own} class="btn btn-sm">{pgettext("button", "Open")}</.link>
    """
  end

  attr :older, :string, required: true, doc: "of `QPBX.Directory.all_history/4`"
  attr :path, :any, required: true, doc: "of a page's path by its `before`"
  attr :first?, :boolean, required: true

  @doc "To the page further back and to the first one."
  def pages(assigns) do
    ~H"""
    <div class="flex gap-2">
      <.link :if={!@first?} patch={@path.(nil)} id="newest" class="btn btn-sm">
        {gettext("Newest")}
      </.link>
      <.link :if={@older} patch={@path.(@older)} id="older" class="btn btn-sm">
        {gettext("Older")}
      </.link>
    </div>
    """
  end

  attr :scope, Scope, required: true
  attr :cell, :string, required: true, doc: "its name"
  attr :page, :string, required: true, doc: "of `QPBX.Web.CellPage`"
  attr :of, :string, default: nil, doc: "the company's or the alert's id, for its page"
  attr :rest, :global
  slot :inner_block, required: true

  @doc "Opens a page of a cell with a pass (`QPBX.Web.CellController`)."
  def open(assigns) do
    query = if assigns.of, do: [page: assigns.page, id: assigns.of], else: [page: assigns.page]
    assigns = assign(assigns, :href, href(assigns.scope, assigns.cell, query))

    ~H"""
    <.link href={@href} method="post" {@rest}>{render_slot(@inner_block)}</.link>
    """
  end

  attr :alert, :map, required: true
  attr :scope, Scope, required: true
  attr :id, :string, required: true

  @doc "The way to a cell's alert, to acknowledge and resolve there; nothing for one of this installation."
  def open_alert(assigns) do
    # Those not shown here are on the cell's list.
    page =
      if assigns.alert.kind == "cell_more",
        do: [page: "alerts"],
        else: [page: "alert", of: assigns.alert.data["id"]]

    assigns = assign(assigns, :page, page)

    ~H"""
    <.open
      :if={QPBX.Notify.cell_alert?(@alert)}
      scope={@scope}
      cell={@alert.data["cell"]}
      {@page}
      id={@id}
      class="btn btn-ghost btn-xs"
    >
      {gettext("Open cell")}
    </.open>
    """
  end

  defp href(%Scope{kind: :platform}, cell, query), do: ~p"/platform/cells/#{cell}/open?#{query}"
  defp href(%Scope{kind: :reseller}, cell, query), do: ~p"/reseller/cells/#{cell}/open?#{query}"
end
