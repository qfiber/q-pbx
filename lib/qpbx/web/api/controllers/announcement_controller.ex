defmodule QPBX.Web.Api.AnnouncementController do
  @moduledoc "Announcements (tenant keys): a recording played to the caller, then the next destination."
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.Announcement

  @announcement Schemas.of(Announcement, "Announcement")
  @input Schemas.input(Announcement, "AnnouncementInput", ~w(name prompt_id))

  def operation(:index),
    do:
      op("Announcements", "List announcements", "read", :tenant,
        params: Page.params(),
        response: {:list, @announcement}
      )

  def operation(:show),
    do: op("Announcements", "Get an announcement", "read", :tenant, response: @announcement)

  def operation(:create),
    do:
      op(
        "Announcements",
        "Create an announcement: prompt_id (one of the company's prompts), skippable (any key ends it), next_type, next_id or next_number (where the call goes after it, as for a number's destination; none: hang up)",
        "write",
        :tenant,
        body: @input,
        status: 201,
        response: @announcement
      )

  def operation(:update),
    do:
      op("Announcements", "Change an announcement", "write", :tenant,
        body: @input,
        response: @announcement
      )

  def operation(:delete),
    do: op("Announcements", "Delete an announcement", "write", :tenant, response: nil)

  def index(conn, params), do: paged(conn, Core.list_announcements(scope(conn)), params)
  def show(conn, %{"id" => id}), do: data(conn, Core.get_announcement!(scope(conn), id))

  def create(conn, params) do
    with {:ok, a} <- Core.create_announcement(scope(conn), params, actor(conn)),
         do: data(conn, a, 201)
  end

  def update(conn, %{"id" => id} = params) do
    a = Core.get_announcement!(scope(conn), id)

    with {:ok, a} <-
           Core.update_announcement(scope(conn), a, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, a)
  end

  def delete(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_announcement(
          scope(conn),
          Core.get_announcement!(scope(conn), id),
          actor(conn)
        ),
        204
      )
end
