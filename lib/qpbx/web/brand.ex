defmodule QPBX.Web.Brand do
  @moduledoc """
  Assigns `@brand` (`QPBX.Core.brand/1`) to every portal page: the signed-in account's, else that
  of the address the visitor came to.
  """
  import Plug.Conn
  alias QPBX.Core

  def init(opts), do: opts

  def call(%{assigns: %{current_account: %{} = account}} = conn, _),
    do: assign(conn, :brand, Core.brand(account))

  def call(conn, _), do: assign(conn, :brand, Core.brand_of_host(conn.host))
end
