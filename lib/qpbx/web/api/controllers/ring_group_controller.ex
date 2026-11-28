defmodule QPBX.Web.Api.RingGroupController do
  @moduledoc "Ring groups (tenant keys): members in order, how they ring, where unanswered calls go."
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.RingGroup

  @group Schemas.of(RingGroup, "RingGroup")
  @input Schemas.input(RingGroup, "RingGroupInput", ~w(name))

  def operation(:index),
    do:
      op("Ring groups", "List ring groups", "read", :tenant,
        params: Page.params(),
        response: {:list, @group}
      )

  def operation(:show),
    do: op("Ring groups", "Get a ring group", "read", :tenant, response: @group)

  def operation(:create),
    do:
      op("Ring groups", "Create a ring group (members in ring order)", "write", :tenant,
        body: @input,
        status: 201,
        response: @group
      )

  def operation(:update),
    do:
      op("Ring groups", "Change a ring group (members given replace the list)", "write", :tenant,
        body: @input,
        response: @group
      )

  def operation(:delete),
    do: op("Ring groups", "Delete a ring group", "write", :tenant, response: nil)

  def index(conn, params), do: paged(conn, Core.list_ring_groups(scope(conn)), params)
  def show(conn, %{"id" => id}), do: data(conn, Core.get_ring_group!(scope(conn), id))

  def create(conn, params) do
    with {:ok, g} <- Core.create_ring_group(scope(conn), params, actor(conn)),
         do: data(conn, g, 201)
  end

  def update(conn, %{"id" => id} = params) do
    g = Core.get_ring_group!(scope(conn), id)

    with {:ok, g} <-
           Core.update_ring_group(scope(conn), g, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, g)
  end

  def delete(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_ring_group(scope(conn), Core.get_ring_group!(scope(conn), id), actor(conn)),
        204
      )

  defp scope(conn), do: conn.assigns.current_scope
  defp actor(conn), do: conn.assigns.api_key
end
