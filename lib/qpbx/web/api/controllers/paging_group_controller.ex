defmodule QPBX.Web.Api.PagingGroupController do
  @moduledoc "Paging groups (tenant keys): a number that speaks to the desk phones of its extensions at once."
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.PagingGroup

  @group Schemas.of(PagingGroup, "PagingGroup")
  @input Schemas.input(PagingGroup, "PagingGroupInput", ~w(name number))

  def operation(:index),
    do:
      op("Paging groups", "List paging groups", "read", :tenant,
        params: Page.params(),
        response: {:list, @group}
      )

  def operation(:show),
    do: op("Paging groups", "Get a paging group", "read", :tenant, response: @group)

  def operation(:create),
    do:
      op("Paging groups", "Create a paging group", "write", :tenant,
        body: @input,
        status: 201,
        response: @group
      )

  def operation(:update),
    do:
      op(
        "Paging groups",
        "Change a paging group (extensions given replace the list)",
        "write",
        :tenant,
        body: @input,
        response: @group
      )

  def operation(:delete),
    do: op("Paging groups", "Delete a paging group", "write", :tenant, response: nil)

  def index(conn, params), do: paged(conn, Core.list_paging_groups(scope(conn)), params)
  def show(conn, %{"id" => id}), do: data(conn, Core.get_paging_group!(scope(conn), id))

  def create(conn, params) do
    with {:ok, g} <- Core.create_paging_group(scope(conn), params, actor(conn)),
         do: data(conn, g, 201)
  end

  def update(conn, %{"id" => id} = params) do
    g = Core.get_paging_group!(scope(conn), id)

    with {:ok, g} <-
           Core.update_paging_group(scope(conn), g, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, g)
  end

  def delete(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_paging_group(
          scope(conn),
          Core.get_paging_group!(scope(conn), id),
          actor(conn)
        ),
        204
      )
end
