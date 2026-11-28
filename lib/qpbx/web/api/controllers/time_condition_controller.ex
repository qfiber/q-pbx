defmodule QPBX.Web.Api.TimeConditionController do
  @moduledoc """
  Time conditions and holidays (tenant keys): open hours in the tenant's time zone, where calls
  go when open and closed, the "closed now" override.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.{Holiday, TimeCondition}

  @tc Schemas.of(TimeCondition, "TimeCondition")
  @input Schemas.input(TimeCondition, "TimeConditionInput", ~w(name))
  @holiday Schemas.of(Holiday, "Holiday")
  @holiday_input Schemas.input(Holiday, "HolidayInput", ~w(name starts_on))
  @override %{
    "x-name": "OverrideInput",
    type: "object",
    required: ["override"],
    properties: %{
      override: %{
        type: ["string", "null"],
        enum: ["closed", "open", nil],
        description: "null: back to the schedule"
      }
    }
  }

  def operation(:index),
    do:
      op("Time conditions", "List time conditions", "read", :tenant,
        params: Page.params(),
        response: {:list, @tc}
      )

  def operation(:show),
    do: op("Time conditions", "Get a time condition", "read", :tenant, response: @tc)

  def operation(:create),
    do:
      op("Time conditions", "Create a time condition", "write", :tenant,
        body: @input,
        status: 201,
        response: @tc
      )

  def operation(:update),
    do:
      op(
        "Time conditions",
        "Change a time condition (rules given replace the list)",
        "write",
        :tenant,
        body: @input,
        response: @tc
      )

  def operation(:override),
    do:
      op(
        "Time conditions",
        "Close or open now by hand, or back to the schedule",
        "write",
        :tenant,
        body: @override,
        response: @tc
      )

  def operation(:delete),
    do: op("Time conditions", "Delete a time condition", "write", :tenant, response: nil)

  def operation(:holidays),
    do:
      op("Time conditions", "List holidays", "read", :tenant,
        params: Page.params(),
        response: {:list, @holiday}
      )

  def operation(:create_holiday),
    do:
      op("Time conditions", "Add a holiday (ends_on defaults to starts_on)", "write", :tenant,
        body: @holiday_input,
        status: 201,
        response: @holiday
      )

  def operation(:delete_holiday),
    do: op("Time conditions", "Remove a holiday", "write", :tenant, response: nil)

  def index(conn, params), do: paged(conn, Core.list_time_conditions(scope(conn)), params)
  def show(conn, %{"id" => id}), do: data(conn, Core.get_time_condition!(scope(conn), id))

  def create(conn, params) do
    with {:ok, tc} <- Core.create_time_condition(scope(conn), params, actor(conn)),
         do: data(conn, tc, 201)
  end

  def update(conn, %{"id" => id} = params) do
    tc = Core.get_time_condition!(scope(conn), id)

    with {:ok, tc} <-
           Core.update_time_condition(scope(conn), tc, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, tc)
  end

  def override(conn, %{"id" => id} = params) do
    tc = Core.get_time_condition!(scope(conn), id)

    case params["override"] do
      o when o in [nil, "closed", "open"] ->
        with {:ok, tc} <- Core.set_time_condition_override(scope(conn), tc, o, actor(conn)),
             do: data(conn, tc)

      _ ->
        {:error, {:bad_request, ~s(override must be "closed", "open" or null.)}}
    end
  end

  def delete(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_time_condition(
          scope(conn),
          Core.get_time_condition!(scope(conn), id),
          actor(conn)
        ),
        204
      )

  def holidays(conn, params), do: paged(conn, Core.list_holidays(scope(conn)), params)

  def create_holiday(conn, params) do
    with {:ok, h} <- Core.create_holiday(scope(conn), params, actor(conn)), do: data(conn, h, 201)
  end

  def delete_holiday(conn, %{"id" => id}),
    do: reply(conn, Core.delete_holiday(scope(conn), id, actor(conn)), 204)

  defp scope(conn), do: conn.assigns.current_scope
  defp actor(conn), do: conn.assigns.api_key
end
