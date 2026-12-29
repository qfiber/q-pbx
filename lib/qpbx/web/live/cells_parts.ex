defmodule QPBX.Web.CellsParts do
  @moduledoc """
  What the directory's pages over all cells share (`Cells.CompaniesLive`, `Cells.CallsLive`): asking them beside
  the page, the cells that did not answer, and the way into one.
  """
  use QPBX.Web, :html
  import Phoenix.LiveView, only: [connected?: 1, start_async: 3]
  alias QPBX.Core.Scope

  @doc """
  Asks the cells with `ask` (of the signed-in person's scope) once the page is connected; the page gets the answer as
  `:cells` in `handle_async/3`.
  """
  def ask(socket, ask) do
    scope = socket.assigns.current_scope

    if connected?(socket),
      do: start_async(socket, :cells, fn -> ask.(scope) end),
      else: socket
  end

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
          <li :for={{name, why} <- @answer.silent} id={"silent-#{name}"} dir="ltr">
            <span class="font-semibold">{name}</span>
            <span :if={@scope.kind == :platform}>{why}</span>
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

  @doc "What an empty list says: never that there is nothing while a cell is silent."
  def empty(%{silent: []}), do: gettext("Nothing here yet.")
  def empty(_answer), do: gettext("Nothing in the cells that answered.")

  attr :scope, Scope, required: true
  attr :cell, :string, required: true, doc: "its name"
  attr :page, :string, required: true, doc: "of `QPBX.Web.CellPage`"
  attr :of, :string, default: nil, doc: "the company's id, for its page"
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

  defp href(%Scope{kind: :platform}, cell, query), do: ~p"/platform/cells/#{cell}/open?#{query}"
  defp href(%Scope{kind: :reseller}, cell, query), do: ~p"/reseller/cells/#{cell}/open?#{query}"
end
