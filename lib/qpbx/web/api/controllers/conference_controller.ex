defmodule QPBX.Web.Api.ConferenceController do
  @moduledoc "Conference rooms (tenant keys): number, PINs (never returned), waiting for a moderator."
  use QPBX.Web, :api_controller
  alias QPBX.{Core, Telephony}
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

  @member %{
    type: "object",
    properties: %{
      id: %{type: "integer", description: "FreeSWITCH's number for the member in the room"},
      call_id: %{type: "string"},
      number: %{type: ["string", "null"]},
      name: %{type: ["string", "null"]},
      moderator: %{type: "boolean"},
      muted: %{type: "boolean"},
      talking: %{type: "boolean"},
      seconds: %{type: "integer", description: "in the room"}
    }
  }

  @live %{
    type: "object",
    properties: %{
      live: %{type: "boolean", description: "someone is in the room"},
      locked: %{type: "boolean"},
      recording: %{type: "boolean"},
      members: %{type: "array", items: @member}
    }
  }

  def operation(:live),
    do:
      op(
        "Conference rooms",
        "Who is in the room now (muted, talking, moderator)",
        "calls",
        :tenant,
        response: @live
      )

  def operation(:control),
    do:
      op(
        "Conference rooms",
        "Control a live room: mute, unmute or kick a member; lock, unlock; record, stop_recording",
        "calls",
        :tenant,
        body: %{
          type: "object",
          required: ["action"],
          properties: %{
            action: %{type: "string", enum: Telephony.conference_actions()},
            member_id: %{type: "integer", description: "mute, unmute and kick"}
          }
        },
        response: nil
      )

  def live(conn, %{"id" => id}), do: data(conn, Telephony.conference_live(scope(conn), id))

  def control(conn, %{"id" => id, "action" => action} = params) when is_binary(action),
    do:
      reply(
        conn,
        Telephony.conference_action(
          scope(conn),
          id,
          action,
          params["member_id"],
          actor(conn)
        )
      )

  def control(_conn, _), do: {:error, {:bad_request, "action is required"}}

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
