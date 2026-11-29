defmodule QPBX.Web.Api.ParkingController do
  @moduledoc "Call parking (tenant keys): the settings and the calls parked now."
  use QPBX.Web, :api_controller
  alias QPBX.{Core, Telephony}
  alias QPBX.Core.ParkingLot

  @lot Schemas.of(ParkingLot, "Parking")
  @input Schemas.input(ParkingLot, "ParkingInput")

  def operation(:show),
    do: op("Call parking", "The parking settings", "read", :tenant, response: @lot)

  def operation(:update),
    do:
      op("Call parking", "Change the parking settings", "admin", :tenant,
        body: @input,
        response: @lot
      )

  def operation(:calls),
    do:
      op("Call parking", "The calls parked now, by slot", "read", :tenant,
        response:
          {:list,
           %{
             type: "object",
             properties: %{
               slot: %{type: "string"},
               caller: %{type: ["string", "null"]},
               parker: %{type: ["string", "null"], description: "the extension that parked it"},
               since: %{type: "string", format: "date-time"}
             }
           }}
      )

  def show(conn, _), do: data(conn, Core.parking(scope(conn)))

  def update(conn, params),
    do: reply(conn, Core.save_parking(scope(conn), params, conn.assigns.api_key))

  def calls(conn, _), do: data(conn, Telephony.parked_calls(scope(conn)))

  defp scope(conn), do: conn.assigns.current_scope
end
