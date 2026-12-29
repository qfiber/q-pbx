defmodule QPBX.Web.Api.ResellerController do
  @moduledoc """
  Resellers (platform keys, `docs/RESELLERS.md`): name, slug (fixed once made), the plans its
  companies may be on (`plan_ids`), its limits over all of them. A company is put under one with
  `reseller_id` on `PATCH /v1/tenants/:id`.
  """
  use QPBX.Web, :api_controller
  alias QPBX.{Core, Directory}
  alias QPBX.Core.{Reseller, ResellerAdmin}

  plug QPBX.Web.DirectoryOnly when action in [:cells, :put_cells]

  @tag "Resellers"
  @reseller Schemas.of(Reseller, "Reseller", 0)
  @cells %{
    "x-name": "ResellerCells",
    type: "object",
    properties: %{cells: %{type: "array", items: %{type: "string"}}},
    required: ["cells"]
  }
  @admin Schemas.of(ResellerAdmin, "ResellerAdmin", 0)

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

  def operation(:admins),
    do:
      op(@tag, "A reseller's admins", "read", :platform,
        params: Page.params(),
        response: {:list, @admin}
      )

  def operation(:cells),
    do:
      op(
        @tag,
        "On a directory: the cells a reseller may be in (404 elsewhere)",
        "read",
        :platform,
        response: @cells
      )

  def operation(:put_cells),
    do:
      op(
        @tag,
        "On a directory: choose the cells a reseller may be in, by name (one that has not joined is left out)",
        "write",
        :platform,
        body: @cells,
        response: @cells
      )

  def operation(:invite_admin),
    do:
      op(@tag, "Invite a reseller admin (emailed a setup link)", "write", :platform,
        body: Schemas.input(ResellerAdmin, "ResellerAdminInput", ["name", "email"]),
        status: 201,
        response: @admin
      )

  def operation(:remove_admin),
    do: op(@tag, "Remove a reseller admin", "write", :platform, response: nil)

  def operation(:brand),
    do:
      op(
        @tag,
        "Set a reseller's brand, portal domain and mail server (empty or null: the platform's)",
        "write",
        :platform,
        body: %{
          "x-name": "ResellerBrand",
          type: "object",
          properties: Map.new(Core.brand_fields(), &{&1, %{type: "string", nullable: true}})
        },
        response: @reseller
      )

  def operation(:put_logo),
    do:
      op(
        @tag,
        "Upload a reseller's logo for the light or dark theme (PNG or WebP, 512 KB at most)",
        "write",
        :platform,
        body: {:binary, ["image/png", "image/webp"]},
        response: @reseller
      )

  def operation(:delete_logo),
    do:
      op(@tag, "Remove a reseller's logo (the platform's is shown)", "write", :platform,
        response: @reseller
      )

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

  def admins(conn, %{"id" => id} = params),
    do: paged(conn, Core.list_reseller_admins(Core.get_reseller!(id)), params)

  def cells(conn, %{"id" => id}), do: its_cells(conn, Core.get_reseller!(id))

  def put_cells(conn, %{"id" => id} = params) do
    reseller = Core.get_reseller!(id)

    with {:ok, names} <- names(params["cells"]) do
      :ok = Directory.put_reseller_cells(reseller, names, actor(conn))
      its_cells(conn, reseller)
    end
  end

  defp names(names) do
    if is_list(names) and Enum.all?(names, &is_binary/1),
      do: {:ok, names},
      else: bad_request({:error, "cells must be a list of names"})
  end

  defp its_cells(conn, %{id: id}),
    do: data(conn, %{cells: Enum.map(Directory.reseller_cells(id), & &1.name)})

  def invite_admin(conn, %{"id" => id} = params) do
    with {:ok, admin} <-
           Core.create_reseller_admin(
             Core.get_reseller!(id),
             Map.delete(params, "id"),
             actor(conn)
           ) do
      {:ok, token} = Core.issue_setup_link(admin, actor(conn))
      QPBX.Web.send_setup_link(admin, token)
      reply(conn, {:ok, admin}, 201)
    end
  end

  def remove_admin(conn, %{"id" => id, "admin_id" => admin_id}) do
    case Core.get_reseller_admin(admin_id) do
      %{reseller_id: ^id} = admin ->
        reply(conn, Core.delete_reseller_admin(admin, actor(conn)), 204)

      _ ->
        reply(conn, nil)
    end
  end

  def brand(conn, %{"id" => id} = p),
    do:
      reply(
        conn,
        Core.update_reseller_brand(Core.get_reseller!(id), Map.delete(p, "id"), actor(conn))
      )

  def put_logo(conn, %{"id" => id, "theme" => theme}),
    do: put_brand_logo(conn, Core.get_reseller!(id), theme, & &1)

  def delete_logo(conn, %{"id" => id, "theme" => theme}) when theme in ~w(light dark),
    do: reply(conn, QPBX.Notify.put_brand_logo(Core.get_reseller!(id), theme, nil, actor(conn)))

  def delete_logo(conn, _), do: reply(conn, nil)

  def delete(conn, %{"id" => id}),
    do: reply(conn, QPBX.Notify.delete_reseller(Core.get_reseller!(id), actor(conn)), 204)
end
