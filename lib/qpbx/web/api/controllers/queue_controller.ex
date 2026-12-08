defmodule QPBX.Web.Api.QueueController do
  @moduledoc "Call queues (tenant keys): agents, which one is offered a call first, the longest wait and where callers go after it."
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.Queue

  @queue Schemas.of(Queue, "Queue")
  @input Schemas.input(Queue, "QueueInput", ~w(name))

  def operation(:index),
    do:
      op("Queues", "List queues", "read", :tenant,
        params: Page.params(),
        response: {:list, @queue}
      )

  def operation(:show),
    do: op("Queues", "Get a queue", "read", :tenant, response: @queue)

  def operation(:create),
    do:
      op("Queues", "Create a queue (agents in order)", "write", :tenant,
        body: @input,
        status: 201,
        response: @queue
      )

  def operation(:update),
    do:
      op("Queues", "Change a queue (agents given replace the list)", "write", :tenant,
        body: @input,
        response: @queue
      )

  def operation(:delete),
    do: op("Queues", "Delete a queue", "write", :tenant, response: nil)

  def index(conn, params), do: paged(conn, Core.list_queues(scope(conn)), params)
  def show(conn, %{"id" => id}), do: data(conn, Core.get_queue!(scope(conn), id))

  def create(conn, params) do
    with {:ok, g} <- Core.create_queue(scope(conn), params, actor(conn)),
         do: data(conn, g, 201)
  end

  def update(conn, %{"id" => id} = params) do
    g = Core.get_queue!(scope(conn), id)

    with {:ok, g} <-
           Core.update_queue(scope(conn), g, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, g)
  end

  def delete(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_queue(scope(conn), Core.get_queue!(scope(conn), id), actor(conn)),
        204
      )
end
