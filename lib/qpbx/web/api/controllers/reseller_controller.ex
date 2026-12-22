defmodule QPBX.Web.Api.ResellerController do
  @moduledoc """
  Resellers (platform keys, `docs/RESELLERS.md`): name, slug (fixed once made), the plans its
  companies may be on (`plan_ids`), its limits over all of them. A company is put under one with
  `reseller_id` on `PATCH /v1/tenants/:id`.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.Reseller

  @tag "Resellers"
  @reseller Schemas.of(Reseller, "Reseller", 0)

  def operation(:index),
    do:
      op(@tag, "List resellers", "read", :platform,
        params: Page.params(),
        response: {:list, @reseller}
      )

  def operation(:show), do: op(@tag, "Get a reseller", "read", :platform, response: @reseller)

  def operation(:create),
    do:
      op(@tag, "Create a reseller", "write", :platform,
        body: Schemas.input(Reseller, "ResellerInput", ["name", "slug"]),
        status: 201,
        response: @reseller
      )

  def operation(:update),
    do:
      op(
        @tag,
        "Change a reseller (not its slug); a plan one of its organizations is on cannot be taken away",
        "write",
        :platform,
        body: Schemas.input(Reseller, "ResellerChange"),
        response: @reseller
      )

  def operation(:delete),
    do:
      op(
        @tag,
        "Delete a reseller (422 has_tenants while it has organizations)",
        "write",
        :platform,
        response: nil
      )

  def operation(:suspend),
    do:
      op(
        @tag,
        "Suspend a reseller and all its organizations (sign-in, API keys and calls but emergency ones)",
        "write",
        :platform,
        response: @reseller
      )

  def operation(:resume),
    do: op(@tag, "Lift a reseller's suspension", "write", :platform, response: @reseller)

  def index(conn, params), do: paged(conn, Enum.map(Core.list_resellers(), &elem(&1, 0)), params)
  def show(conn, %{"id" => id}), do: data(conn, Core.get_reseller!(id))
  def create(conn, params), do: reply(conn, Core.create_reseller(params, actor(conn)), 201)

  def update(conn, %{"id" => id} = p),
    do:
      reply(conn, Core.update_reseller(Core.get_reseller!(id), Map.delete(p, "id"), actor(conn)))

  def suspend(conn, %{"id" => id}),
    do: reply(conn, Core.suspend(Core.get_reseller!(id), actor(conn)))

  def resume(conn, %{"id" => id}),
    do: reply(conn, Core.resume(Core.get_reseller!(id), actor(conn)))

  def delete(conn, %{"id" => id}),
    do: reply(conn, Core.delete_reseller(Core.get_reseller!(id), actor(conn)), 204)
end
