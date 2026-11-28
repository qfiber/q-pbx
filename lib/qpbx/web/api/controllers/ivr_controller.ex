defmodule QPBX.Web.Api.IvrController do
  @moduledoc "IVR menus (tenant keys): the greeting, keys and where each goes, timeout and wrong-key handling."
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.Ivr

  @ivr Schemas.of(Ivr, "Ivr")
  @input Schemas.input(Ivr, "IvrInput", ~w(name))

  def operation(:index),
    do:
      op("IVR menus", "List IVR menus", "read", :tenant,
        params: Page.params(),
        response: {:list, @ivr}
      )

  def operation(:show),
    do: op("IVR menus", "Get an IVR menu", "read", :tenant, response: @ivr)

  def operation(:create),
    do:
      op("IVR menus", "Create an IVR menu (options: key and destination)", "write", :tenant,
        body: @input,
        status: 201,
        response: @ivr
      )

  def operation(:update),
    do:
      op("IVR menus", "Change an IVR menu (options given replace the list)", "write", :tenant,
        body: @input,
        response: @ivr
      )

  def operation(:delete),
    do: op("IVR menus", "Delete an IVR menu", "write", :tenant, response: nil)

  def index(conn, params), do: paged(conn, Core.list_ivrs(scope(conn)), params)
  def show(conn, %{"id" => id}), do: data(conn, Core.get_ivr!(scope(conn), id))

  def create(conn, params) do
    with {:ok, g} <- Core.create_ivr(scope(conn), params, actor(conn)),
         do: data(conn, g, 201)
  end

  def update(conn, %{"id" => id} = params) do
    g = Core.get_ivr!(scope(conn), id)

    with {:ok, g} <-
           Core.update_ivr(scope(conn), g, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, g)
  end

  def delete(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_ivr(scope(conn), Core.get_ivr!(scope(conn), id), actor(conn)),
        204
      )

  defp scope(conn), do: conn.assigns.current_scope
  defp actor(conn), do: conn.assigns.api_key
end
