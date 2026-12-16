defmodule QPBX.Web.Api.DestinationClassController do
  @moduledoc "The platform's destination classes (platform keys): the kinds of numbers plans allow."
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.DestinationClass

  @class Schemas.of(DestinationClass, "DestinationClass")

  def operation(:index),
    do:
      op("Numbering", "List destination classes, cheap to costly", "read", :platform,
        params: Page.params(),
        response: {:list, @class}
      )

  def operation(:create),
    do:
      op("Numbering", "Add a destination class", "write", :platform,
        body: Schemas.input(DestinationClass, "DestinationClassInput", ~w(key name)),
        status: 201,
        response: @class
      )

  def operation(:update),
    do:
      op(
        "Numbering",
        "Change a destination class (its key stays); `home` or `abroad` takes it from the other",
        "write",
        :platform,
        body: Schemas.input(DestinationClass, "DestinationClassInput"),
        response: @class
      )

  def operation(:delete),
    do:
      op("Numbering", "Delete a destination class that nothing uses", "write", :platform,
        response: nil
      )

  def index(conn, params), do: paged(conn, Core.list_destination_classes(), params)

  def create(conn, params),
    do: reply(conn, Core.create_destination_class(scope(conn), params, actor(conn)), 201)

  def update(conn, %{"id" => id} = params) do
    class = Core.get_destination_class!(id)
    reply(conn, Core.update_destination_class(scope(conn), class, params, actor(conn)))
  end

  def delete(conn, %{"id" => id}) do
    class = Core.get_destination_class!(id)
    reply(conn, Core.delete_destination_class(scope(conn), class, actor(conn)), 204)
  end
end
