defmodule QPBX.Web.Api.ContactController do
  @moduledoc "The company phonebook (tenant keys): contacts that name callers, shown on desk phones."
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.Contact

  @contact Schemas.of(Contact, "Contact")
  @input Schemas.input(Contact, "ContactInput", ~w(name))

  def operation(:index),
    do:
      op("Contacts", "List the phonebook's contacts", "read", :tenant,
        params: Page.params(),
        response: {:list, @contact}
      )

  def operation(:show),
    do: op("Contacts", "Get a contact", "read", :tenant, response: @contact)

  def operation(:create),
    do:
      op(
        "Contacts",
        "Create a contact: name, company, numbers (up to five, E.164, the first the main number; a caller from any of them gets the contact's name), speed_dial (a short number any extension dials to call the main number; it shares the extensions' numbers)",
        "write",
        :tenant,
        body: @input,
        status: 201,
        response: @contact
      )

  def operation(:update),
    do:
      op("Contacts", "Change a contact", "write", :tenant,
        body: @input,
        response: @contact
      )

  def operation(:delete),
    do: op("Contacts", "Delete a contact", "write", :tenant, response: nil)

  def index(conn, params), do: paged(conn, Core.list_contacts(scope(conn)), params)
  def show(conn, %{"id" => id}), do: data(conn, Core.get_contact!(scope(conn), id))

  def create(conn, params) do
    with {:ok, c} <- Core.create_contact(scope(conn), params, actor(conn)),
         do: data(conn, c, 201)
  end

  def update(conn, %{"id" => id} = params) do
    c = Core.get_contact!(scope(conn), id)

    with {:ok, c} <-
           Core.update_contact(scope(conn), c, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, c)
  end

  def delete(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_contact(
          scope(conn),
          Core.get_contact!(scope(conn), id),
          actor(conn)
        ),
        204
      )
end
