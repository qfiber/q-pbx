defmodule QPBX.Web.Api.NumberController do
  @moduledoc """
  Phone numbers (DIDs). Platform keys add, assign, change and remove them; a reseller's key sees its
  pool and gives them to its organizations; tenant keys see
  their own and point them at a destination. Numbers are E.164.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.Did

  @did Schemas.of(Did, "Number")

  @number_location %{
    type: "object",
    properties: %{
      id: %{type: "string", format: "uuid", description: "the number's"},
      number: %{type: "string", description: "E.164"},
      tenant_id: %{type: "string", format: "uuid"},
      source: %{
        type: ["string", "null"],
        enum: ["callback", "default", nil],
        description:
          "callback: the location whose call-back number it is; default: the company's default; null: none"
      },
      location: Map.put(Schemas.of(QPBX.Core.Location), :type, ["object", "null"])
    }
  }

  def operation(:index),
    do:
      op("Numbers", "List numbers (a tenant or reseller key: its own)", "read", :any,
        reseller: true,
        params: Page.params(),
        response: {:list, @did}
      )

  def operation(:show),
    do: op("Numbers", "Get a number", "read", :any, reseller: true, response: @did)

  def operation(:create),
    do:
      op(
        "Numbers",
        "Add a number at a carrier trunk. Refused on a directory (422): a number is added in one of its cells",
        "write",
        :platform,
        body: Schemas.input(Did, "NumberInput", ~w(number trunk_id)),
        status: 201,
        response: @did
      )

  def operation(:update),
    do:
      op(
        "Numbers",
        "Change a number (tenant_id assigns it, reseller_id gives it to a reseller's pool; moving clears its destination; a reseller's key: tenant_id only, one of its organizations or null)",
        "write",
        :platform,
        reseller: true,
        body: Schemas.input(Did, "NumberInput"),
        response: @did
      )

  def operation(:delete), do: op("Numbers", "Remove a number", "write", :platform, response: nil)

  def operation(:destination),
    do:
      op(
        "Numbers",
        "Point a number at a destination (as anywhere else), and choose its hold music: hold_prompt_id, one of the company's prompts (none: the company's hold music)",
        "write",
        :tenant,
        body: %{
          type: "object",
          required: ["destination_type"],
          properties: %{
            destination_type: %{type: "string", enum: Did.destination_types()},
            destination_id: %{
              type: "string",
              format: "uuid",
              description: "the extension, for type extension"
            },
            destination_number: %{type: "string", description: "E.164, for type external"},
            hold_prompt_id: %{
              type: ["string", "null"],
              format: "uuid",
              description: "the number's hold music: one of the company's prompts"
            }
          }
        },
        response: @did
      )

  def operation(:locations),
    do:
      op(
        "Numbers",
        "Every number with the address its carrier keeps for emergency calls (E911, E112): a platform key, all companies' numbers; a tenant key, its own",
        "read",
        :any,
        params: Page.params(),
        response: {:list, @number_location}
      )

  def operation(:location),
    do:
      op("Numbers", "A number's address for emergency calls", "read", :any,
        response: @number_location
      )

  def index(conn, params), do: paged(conn, Core.list_dids(scope(conn)), params)

  def locations(conn, params),
    do:
      paged(conn, Enum.map(Core.number_locations(scope(conn)), &rendered/1), params,
        order: :given
      )

  def location(conn, %{"id" => id}) do
    case Core.number_location(scope(conn), id) do
      {:ok, row} -> data(conn, rendered(row))
      error -> error
    end
  end

  defp rendered(row), do: %{row | location: Schemas.render(row.location)}
  def show(conn, %{"id" => id}), do: data(conn, Core.get_did!(scope(conn), id))

  def create(conn, params),
    do: reply(conn, Core.create_did(scope(conn), params, actor(conn)), 201)

  def update(conn, %{"id" => id} = p) do
    case scope(conn) do
      %{kind: :reseller} = scope -> give(conn, scope, id, p)
      %{kind: :platform} -> change(conn, id, p)
    end
  end

  defp give(conn, scope, id, %{"tenant_id" => tid}),
    do: reply(conn, Core.assign_reseller_did(scope, id, tid, actor(conn)))

  defp give(_, _, _, _), do: {:error, {:bad_request, "Give tenant_id, or null to take it back."}}

  defp change(conn, id, p),
    do:
      reply(
        conn,
        Core.update_did(
          scope(conn),
          Core.get_did!(scope(conn), id),
          Map.drop(p, ["id"]),
          actor(conn)
        )
      )

  def delete(conn, %{"id" => id}),
    do:
      reply(conn, Core.delete_did(scope(conn), Core.get_did!(scope(conn), id), actor(conn)), 204)

  def destination(conn, %{"id" => id} = p),
    do:
      reply(
        conn,
        Core.set_did_destination(
          scope(conn),
          Core.get_did!(scope(conn), id),
          Map.drop(p, ["id"]),
          actor(conn)
        )
      )
end
