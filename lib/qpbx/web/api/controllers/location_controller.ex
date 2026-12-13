defmodule QPBX.Web.Api.LocationController do
  @moduledoc "A company's locations (tenant keys), for emergency calls (#58)."
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.Location

  @location Schemas.of(Location, "Location")
  @input Schemas.input(Location, "LocationInput", ~w(name country))

  def operation(:index),
    do:
      op("Locations", "List the company's locations", "read", :tenant,
        params: Page.params(),
        response: {:list, @location}
      )

  def operation(:show),
    do: op("Locations", "Get a location", "read", :tenant, response: @location)

  def operation(:create),
    do:
      op(
        "Locations",
        "Create a location: a name; a civic address (country as two letters, region, county, city, district, street, house_number, house_suffix, floor, room, postcode, extra); latitude and longitude, both or neither; callback_number, one of the company's numbers; networks, addresses and prefixes a device registering from is at this location; is_default, the location of devices and extensions with none (one per company)",
        "write",
        :tenant,
        body: @input,
        status: 201,
        response: @location
      )

  def operation(:update),
    do: op("Locations", "Change a location", "write", :tenant, body: @input, response: @location)

  def operation(:delete),
    do:
      op(
        "Locations",
        "Delete a location (devices and extensions there fall back to the next: their extension's, then the default)",
        "write",
        :tenant,
        response: nil
      )

  def index(conn, params), do: paged(conn, Core.list_locations(scope(conn)), params)
  def show(conn, %{"id" => id}), do: data(conn, Core.get_location!(scope(conn), id))

  def create(conn, params) do
    with {:ok, l} <- Core.create_location(scope(conn), params, actor(conn)),
         do: data(conn, l, 201)
  end

  def update(conn, %{"id" => id} = params) do
    l = Core.get_location!(scope(conn), id)

    with {:ok, l} <- Core.update_location(scope(conn), l, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, l)
  end

  def delete(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_location(scope(conn), Core.get_location!(scope(conn), id), actor(conn)),
        204
      )
end
