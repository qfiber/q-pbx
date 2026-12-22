defmodule QPBX.Web.Api.PlanController do
  @moduledoc "Plans (platform keys; a reseller's reads the ones it may give): limits, destination classes, features."
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.Plan

  @plan Schemas.of(Plan, "Plan")

  def operation(:index),
    do:
      op("Plans", "List plans", "read", :platform,
        reseller: true,
        params: Page.params(),
        response: {:list, @plan}
      )

  def operation(:show),
    do: op("Plans", "Get a plan", "read", :platform, reseller: true, response: @plan)

  def operation(:create),
    do:
      op("Plans", "Create a plan", "write", :platform,
        body: Schemas.input(Plan, "PlanInput", ["name"]),
        status: 201,
        response: @plan
      )

  def operation(:update),
    do:
      op("Plans", "Change a plan (its tenants get the new limits at once)", "write", :platform,
        body: Schemas.input(Plan, "PlanInput"),
        response: @plan
      )

  def index(conn, params), do: paged(conn, plans(scope(conn)), params)
  def show(conn, %{"id" => id}), do: reply(conn, Enum.find(plans(scope(conn)), &(&1.id == id)))

  defp plans(%{kind: :reseller} = scope), do: Core.list_reseller_plans(scope)
  defp plans(%{kind: :platform}), do: Core.list_plans()

  def create(conn, params), do: reply(conn, Core.create_plan(params, actor(conn)), 201)

  def update(conn, %{"id" => id} = p),
    do: reply(conn, Core.update_plan(Core.get_plan!(id), p, actor(conn)))
end
