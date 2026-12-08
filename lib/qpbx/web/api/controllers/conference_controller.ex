defmodule QPBX.Web.Api.ConferenceController do
  @moduledoc "Conference rooms (tenant keys): number, PINs (never returned), waiting for a moderator."
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.Conference

  @room Schemas.of(Conference, "Conference")
  @input Schemas.input(Conference, "ConferenceInput", ~w(name), %{
           pin: %{
             type: ["string", "null"],
             description: "4 to 10 digits; left out keeps the saved one"
           },
           moderator_pin: %{
             type: ["string", "null"],
             description: "4 to 10 digits; joins as moderator; left out keeps the saved one"
           },
           remove_pin: %{type: "boolean", description: "drop the participants' PIN"},
           remove_moderator_pin: %{type: "boolean", description: "drop the moderator PIN"}
         })

  def operation(:index),
    do:
      op("Conference rooms", "List conference rooms", "read", :tenant,
        params: Page.params(),
        response: {:list, @room}
      )

  def operation(:show),
    do: op("Conference rooms", "Get a conference room", "read", :tenant, response: @room)

  def operation(:create),
    do:
      op("Conference rooms", "Create a conference room", "write", :tenant,
        body: @input,
        status: 201,
        response: @room
      )

  def operation(:update),
    do:
      op("Conference rooms", "Change a conference room", "write", :tenant,
        body: @input,
        response: @room
      )

  def operation(:delete),
    do: op("Conference rooms", "Delete a conference room", "write", :tenant, response: nil)

  def index(conn, params), do: paged(conn, Core.list_conferences(scope(conn)), params)
  def show(conn, %{"id" => id}), do: data(conn, Core.get_conference!(scope(conn), id))

  def create(conn, params) do
    with {:ok, room} <- Core.create_conference(scope(conn), params, actor(conn)),
         do: data(conn, room, 201)
  end

  def update(conn, %{"id" => id} = params) do
    room = Core.get_conference!(scope(conn), id)

    with {:ok, room} <-
           Core.update_conference(scope(conn), room, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, room)
  end

  def delete(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_conference(scope(conn), Core.get_conference!(scope(conn), id), actor(conn)),
        204
      )
end
