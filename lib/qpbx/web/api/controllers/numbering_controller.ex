defmodule QPBX.Web.Api.NumberingController do
  @moduledoc """
  Number classes, special numbers and emergency routes (platform keys), and the number format: the platform's
  default with a platform key, the tenant's own with a tenant key.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.{CountrySpecialNumbers, EmergencyRoute, NumberClass, NumberRule}

  @class Schemas.of(NumberClass, "NumberClass")
  @special Schemas.of(CountrySpecialNumbers, "SpecialNumbers")
  @emergency Schemas.of(EmergencyRoute, "EmergencyRoute")
  @rule Schemas.of(NumberRule, "NumberFormat")

  def operation(:classes),
    do:
      op("Numbering", "List number classes", "read", :platform,
        params: Page.params(),
        response: {:list, @class}
      )

  def operation(:create_class),
    do:
      op("Numbering", "Add a number class", "write", :platform,
        body: Schemas.input(NumberClass, "NumberClassInput", ~w(prefix class)),
        status: 201,
        response: @class
      )

  def operation(:delete_class),
    do: op("Numbering", "Delete a number class", "write", :platform, response: nil)

  def operation(:special),
    do:
      op("Numbering", "List the special numbers of other countries", "read", :platform,
        params: Page.params(),
        response: {:list, @special}
      )

  def operation(:put_special),
    do:
      op(
        "Numbering",
        "Set a country's special numbers (the platform's own are in its number format)",
        "write",
        :platform,
        body:
          Schemas.input(
            CountrySpecialNumbers,
            "SpecialNumbersInput",
            ~w(country_code numbers)
          ),
        response: @special
      )

  def operation(:delete_special),
    do: op("Numbering", "Delete a country's special numbers", "write", :platform, response: nil)

  def operation(:emergency),
    do:
      op("Numbering", "List emergency routes", "read", :platform,
        params: Page.params(),
        response: {:list, @emergency}
      )

  def operation(:create_emergency),
    do:
      op("Numbering", "Add an emergency route", "write", :platform,
        body: Schemas.input(EmergencyRoute, "EmergencyRouteInput", ~w(number trunk_id)),
        status: 201,
        response: @emergency
      )

  def operation(:delete_emergency),
    do: op("Numbering", "Delete an emergency route", "write", :platform, response: nil)

  def operation(:format),
    do:
      op(
        "Numbering",
        "The number format in force (platform default, or the tenant's)",
        "read",
        :any,
        response: @rule
      )

  def operation(:put_format),
    do:
      op(
        "Numbering",
        "Set the number format: the platform's default, or the tenant's own (its country_code only the platform changes, with /v1/tenants/:id/number-format)",
        "write",
        :any,
        body: Schemas.input(NumberRule, "NumberFormatInput"),
        response: @rule
      )

  def operation(:reset_format),
    do:
      op(
        "Numbering",
        "Go back to the platform's number format (refused, other_country, for a tenant in another country)",
        "write",
        :tenant,
        response: nil
      )

  def operation(:tenant_format),
    do: op("Numbering", "A tenant's number format", "read", :platform, response: @rule)

  def operation(:put_tenant_format),
    do:
      op(
        "Numbering",
        "Set a tenant's number format. Its country_code decides which calls count as calls at home, and its emergency routes.",
        "write",
        :platform,
        body: Schemas.input(NumberRule, "NumberFormatInput"),
        response: @rule
      )

  def operation(:reset_tenant_format),
    do:
      op("Numbering", "Put a tenant back on the platform's number format", "write", :platform,
        response: nil
      )

  def classes(conn, params), do: paged(conn, Core.list_number_classes(), params)

  def create_class(conn, params),
    do: reply(conn, Core.create_number_class(scope(conn), params, actor(conn)), 201)

  def delete_class(conn, %{"id" => id}),
    do: reply(conn, Core.delete_number_class(scope(conn), id, actor(conn)), 204)

  def special(conn, params), do: paged(conn, Core.list_special_numbers(), params)

  def put_special(conn, params),
    do: reply(conn, Core.put_special_numbers(scope(conn), params, actor(conn)))

  def delete_special(conn, %{"id" => id}),
    do: reply(conn, Core.delete_special_numbers(scope(conn), id, actor(conn)), 204)

  def emergency(conn, params), do: paged(conn, Core.list_emergency_routes(), params)

  def create_emergency(conn, params),
    do: reply(conn, Core.create_emergency_route(scope(conn), params, actor(conn)), 201)

  def delete_emergency(conn, %{"id" => id}),
    do: reply(conn, Core.delete_emergency_route(scope(conn), id, actor(conn)), 204)

  def format(conn, _), do: data(conn, Core.number_rule(scope(conn)))

  def put_format(conn, params),
    do: reply(conn, Core.put_number_rule(scope(conn), params, actor(conn)))

  def tenant_format(conn, %{"tenant_id" => id}),
    do: data(conn, Core.number_rule(tenant_scope(id)))

  def put_tenant_format(conn, %{"tenant_id" => id} = params) do
    %{tenant_id: tid} = tenant_scope(id)

    reply(
      conn,
      Core.put_tenant_number_rule(scope(conn), tid, Map.delete(params, "tenant_id"), actor(conn))
    )
  end

  def reset_tenant_format(conn, %{"tenant_id" => id}),
    do:
      reply(
        conn,
        Core.reset_tenant_number_rule(scope(conn), tenant_scope(id).tenant_id, actor(conn)),
        204
      )

  # An unknown tenant is a 404.
  defp tenant_scope(id), do: %Core.Scope{kind: :tenant, tenant_id: Core.get_tenant!(id).id}

  def reset_format(conn, _),
    do: reply(conn, Core.reset_number_rule(scope(conn), actor(conn)), 204)
end
