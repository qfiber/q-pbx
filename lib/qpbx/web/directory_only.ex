defmodule QPBX.Web.DirectoryOnly do
  @moduledoc "Routes that exist only on the directory of several cells (`QPBX.Directory.enabled?/0`): 404 elsewhere."
  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _) do
    if QPBX.Directory.enabled?(),
      do: conn,
      else: raise(Phoenix.Router.NoRouteError, conn: conn, router: QPBX.Web.Router)
  end
end
